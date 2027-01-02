// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation
import Synchronization
import XCTest
@testable import DishEngine

private final class TelemetryReaderMetrics: Sendable {
    let done = Atomic<Bool>(false)
    let tornCount = Atomic<UInt64>(0)
    let readCount = Atomic<UInt64>(0)
}

/// Tests lock-free `ScreenTelemetrySeqlock` torn-read freedom and end-to-end
/// loopback population of `ScreenTelemetrySnapshot` from `VIDEO` `capture10us`,
/// `encode10us`, `VIDEO_FLAG_HDR10`, `PONG`, and `0x07 CURSOR`.
final class ScreenTelemetryTests: XCTestCase {

    func testLoopbackPopulatesLockFreeTelemetrySnapshotFromWireTimingsAndCursor() throws {
        let (hostFd, hostPort) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { Darwin.close(hostFd) }

        let pairingKey = Data(repeating: 0x6D, count: 32)
        let hostSalt = Data((0 ..< 16).map { UInt8($0 + 5) })
        let streamId: UInt32 = 0x2030_4050
        let decodedExp = expectation(description: "HDR10 frame decoded")
        let client = try XCTUnwrap(ScreenMediaClient(pairingKey: pairingKey))
        defer { client.stop() }

        let downKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey, streamSalt: hostSalt, viewerSalt: client.viewerSalt, streamId: streamId, direction: .down
        )
        XCTAssertTrue(openHdrTestStream(client: client, hostPort: hostPort, streamId: streamId, hostSalt: hostSalt, decodedExp: decodedExp))

        let clientAddr = try XCTUnwrap(DataPlaneTestHelpers.receiveSender(fd: hostFd))
        try sendCursorAndHdrVideo(fd: hostFd, clientAddr: clientAddr, streamId: streamId, downKey: downKey)
        wait(for: [decodedExp], timeout: 5)
        Thread.sleep(forTimeInterval: 0.05)

        let snap = client.telemetrySnapshot(encoderName: "RTX 4090 (NVENC)")
        XCTAssertEqual(snap.captureUs, 620)
        XCTAssertEqual(snap.encodeUs, 1150)
        XCTAssertEqual(snap.hostQueueUs, 180)
        XCTAssertEqual(snap.clientDecodeUs, 900)
        XCTAssertEqual(snap.codec, "hevc")
        XCTAssertEqual(snap.hdr, "hdr10")
        XCTAssertTrue(snap.hdrActive)
        XCTAssertEqual(snap.displayMode, "virtual_driver_encode")
        XCTAssertEqual(snap.strategyActive, "virtual_driver_encode")
        XCTAssertEqual(snap.soundStrategyActive, "virtual_sink")
        XCTAssertEqual(snap.virtualRefreshHz, 240)
        XCTAssertEqual(snap.encoderBackend, "RTX 4090 (NVENC)")
        XCTAssertFalse(snap.softwareEncoder)
    }

    func testTelemetrySeqlockConcurrentReadersNeverSeeTornSnapshot() {
        let seqlock = ScreenTelemetrySeqlock()
        let metrics = TelemetryReaderMetrics()
        let group = DispatchGroup()

        for _ in 0 ..< 2 {
            group.enter()
            let reader = Thread {
                defer { group.leave() }
                while !metrics.done.load(ordering: .acquiring) {
                    if let hot = seqlock.readHotValues(), hot.captureUs > 0 {
                        metrics.readCount.wrappingAdd(1, ordering: .relaxed)
                        let step = hot.captureUs / 10
                        if hot.encodeUs != step * 20 || hot.hostQueueUs != step * 30 || hot.networkRttUs != step * 40 {
                            metrics.tornCount.wrappingAdd(1, ordering: .relaxed)
                        }
                    }
                }
            }
            reader.start()
        }

        for step in 1 ... 10000 {
            seqlock.write(ScreenTelemetryHotValues(
                captureUs: step * 10,
                encodeUs: step * 20,
                hostQueueUs: step * 30,
                networkRttUs: step * 40,
                hdr10Active: (step & 1) == 0
            ))
        }
        metrics.done.store(true, ordering: .releasing)
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(metrics.tornCount.load(ordering: .acquiring), 0, "seqlock readers must never observe a torn write")
        XCTAssertGreaterThan(metrics.readCount.load(ordering: .acquiring), 0)
    }

    func testConcurrentStopAndStopAsyncSerializeTelemetrySeqlockReset() throws {
        let (hostFd, hostPort) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { Darwin.close(hostFd) }

        let pairingKey = Data(repeating: 0x6E, count: 32)
        let hostSalt = Data((0 ..< 16).map { UInt8($0 + 9) })
        let streamId: UInt32 = 0x2030_4051
        let decodedExp = expectation(description: "HDR10 frame decoded before concurrent stop")
        let client = try XCTUnwrap(ScreenMediaClient(pairingKey: pairingKey))

        let downKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey, streamSalt: hostSalt, viewerSalt: client.viewerSalt, streamId: streamId, direction: .down
        )
        XCTAssertTrue(openHdrTestStream(client: client, hostPort: hostPort, streamId: streamId, hostSalt: hostSalt, decodedExp: decodedExp))
        let clientAddr = try XCTUnwrap(DataPlaneTestHelpers.receiveSender(fd: hostFd))
        try sendCursorAndHdrVideo(fd: hostFd, clientAddr: clientAddr, streamId: streamId, downKey: downKey)
        wait(for: [decodedExp], timeout: 5)

        // Fire stopAsync() and concurrent stop() calls together to confirm
        // telemetrySeqlock.reset() serializes inside lifecycle without races.
        let group = DispatchGroup()
        client.stopAsync()
        for _ in 0 ..< 3 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                client.stop()
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        let after = client.telemetrySnapshot()
        XCTAssertEqual(after.captureUs, 0)
        XCTAssertEqual(after.encodeUs, 0)
        XCTAssertEqual(after.clientDecodeUs, 0)
    }

    private func openHdrTestStream(
        client: ScreenMediaClient,
        hostPort: UInt16,
        streamId: UInt32,
        hostSalt: Data,
        decodedExp: XCTestExpectation
    ) -> Bool {
        let stream = ScreenStreamDto(
            id: streamId,
            port: Int(hostPort),
            salt: hexEncodeLower(hostSalt),
            viewerTag: client.expectedViewerTag,
            aead: MediaAead.chacha20Poly1305.rawValue,
            video: ScreenStreamVideoDto(
                codec: "hevc",
                width: 2560,
                height: 1440,
                fps: 120,
                hdr: "hdr10",
                bitDepth: 10,
                colorSpace: "bt2020pq",
                displayMode: "virtual_driver_encode",
                virtualRefreshHz: 240,
                cursorChannel: true
            ),
            audio: ScreenStreamAudioDto(soundStrategy: "virtual_sink"),
            reportEveryFrames: 1
        )
        return client.openStream(
            hostIP: "127.0.0.1",
            stream: stream,
            videoEnabled: true,
            audioEnabled: false,
            enableAudioHardware: false,
            customVideoSink: { frame in
                decodedExp.fulfill()
                return DecodedVideoEvent(
                    frame: frame.frame,
                    isKeyframe: frame.isKeyframe,
                    isHdr10: frame.isHdr10,
                    captureUs: frame.captureUs,
                    encodeUs: frame.encodeUs,
                    sendTimeUs: frame.sendTimeUs,
                    captureAgeUs: frame.captureAgeUs,
                    arrivalUs: frame.completedAtUs,
                    decodeUs: 900,
                    width: 2560,
                    height: 1440,
                    failed: false
                )
            }
        )
    }

    private func sendCursorAndHdrVideo(
        fd: Int32,
        clientAddr: sockaddr_in,
        streamId: UInt32,
        downKey: SymmetricKey
    ) throws {
        let cursor = MediaCursorPacket(flags: MediaFlags.cursorVisible, shapeGen: 1, x: 400, y: 300, hotspotX: 0, hotspotY: 0)
        let cursorDg = try MediaCrypto.seal(
            aead: .chacha20Poly1305, key: downKey, streamId: streamId, packetNumber: 1, plaintext: ScreenWire.encodeCursor(cursor)
        )
        XCTAssertTrue(DataPlaneTestHelpers.send(cursorDg, from: fd, to: clientAddr))

        let video = MediaVideoPacket(
            flags: MediaFlags.videoKeyframe | MediaFlags.videoHdr10,
            capture10us: 62,
            frame: 1,
            refFrame: 0,
            frameBytes: 400,
            dataShards: 1,
            parityShards: 0,
            shard: 0,
            encode10us: 115,
            sendTimeUs: 500_000,
            captureAgeUs: 1950,
            payload: Data(repeating: 0x33, count: 400)
        )
        let videoDg = try MediaCrypto.seal(
            aead: .chacha20Poly1305, key: downKey, streamId: streamId, packetNumber: 2, plaintext: ScreenWire.encodeVideo(video)
        )
        XCTAssertTrue(DataPlaneTestHelpers.send(videoDg, from: fd, to: clientAddr))
    }
}
