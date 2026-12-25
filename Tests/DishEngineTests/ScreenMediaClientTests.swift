// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation
import Synchronization
import XCTest
@testable import DishEngine

/// End-to-end loopback tests for `ScreenMediaClient`:
/// - `viewerTag` validation and single-open-per-viewer rule
/// - `PING` -> `PONG` clock lock
/// - `PROBE` -> `PROBE_ACK` echoing exact received datagram byte length
/// - `VIDEO` shard delivery with Cauchy RS recovery -> `REPORT` with `ackFrame`
/// - `AUDIO` 5 ms Opus with `REDUNDANT` 1-packet recovery into `AudioRingBuffer`
/// - `IDLE` (`videoBlocked`) stats propagation & `END` clean shutdown.
final class ScreenMediaClientTests: XCTestCase {

    private final class LoopbackPeer {
        let fd: Int32
        let streamId: UInt32
        let upKey: SymmetricKey
        let downKey: SymmetricKey
        let clientAddr: sockaddr_in
        var downSeq: UInt64 = 1

        init(fd: Int32, streamId: UInt32, upKey: SymmetricKey, downKey: SymmetricKey, clientAddr: sockaddr_in) {
            self.fd = fd
            self.streamId = streamId
            self.upKey = upKey
            self.downKey = downKey
            self.clientAddr = clientAddr
        }

        func sendDown(_ inner: Data) throws {
            let datagram = try MediaCrypto.seal(
                aead: .chacha20Poly1305,
                key: downKey,
                streamId: streamId,
                packetNumber: downSeq,
                plaintext: inner
            )
            downSeq += 1
            XCTAssertTrue(DataPlaneTestHelpers.send(datagram, from: fd, to: clientAddr))
        }
    }

    func testViewerTagMismatchAndSecondOpenAreRejected() throws {
        let key = Data(repeating: 0x3A, count: 32)
        let client = try XCTUnwrap(ScreenMediaClient(pairingKey: key))
        defer { client.stop() }

        let badStream = ScreenStreamDto(
            id: 7,
            port: 9880,
            salt: String(repeating: "ab", count: 16),
            viewerTag: String(repeating: "00", count: 16),
            aead: "chacha20poly1305",
            video: ScreenStreamVideoDto(codec: "h264", width: 1920, height: 1080, fps: 60),
            reportEveryFrames: 1
        )
        XCTAssertFalse(client.openStream(
            hostIP: "127.0.0.1",
            stream: badStream,
            videoEnabled: true,
            audioEnabled: false,
            enableAudioHardware: false
        ))

        let goodStream = ScreenStreamDto(
            id: 7,
            port: 9880,
            salt: String(repeating: "ab", count: 16),
            viewerTag: client.expectedViewerTag,
            aead: "chacha20poly1305",
            video: ScreenStreamVideoDto(codec: "h264", width: 1920, height: 1080, fps: 60),
            reportEveryFrames: 1
        )
        // First open of stream 7 succeeds; reopening the SAME stream 7 is rejected.
        XCTAssertTrue(client.openStream(
            hostIP: "127.0.0.1",
            stream: goodStream,
            videoEnabled: true,
            audioEnabled: false,
            enableAudioHardware: false,
            customVideoSink: { _ in nil }
        ))
        XCTAssertFalse(
            client.openStream(hostIP: "127.0.0.1", stream: goodStream, videoEnabled: true, audioEnabled: false, enableAudioHardware: false),
            "each stream.id may be opened at most once"
        )
    }

    func testLoopbackMediaLaneExchangesProbePongVideoFecAudioAndEnd() throws {
        let (hostFd, hostPort) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { Darwin.close(hostFd) }

        let pairingKey = Data(repeating: 0x5C, count: 32)
        let hostSalt = Data((0 ..< 16).map { UInt8($0 + 1) })
        let streamId: UInt32 = 0x1020_3040
        let endedReason = Locked<ScreenEndReason?>(nil)
        let endExp = expectation(description: "END received")

        let client = try XCTUnwrap(ScreenMediaClient(
            pairingKey: pairingKey,
            callbacks: ScreenMediaCallbacks(onStreamEnded: { reason in
                endedReason.set(reason)
                endExp.fulfill()
            })
        ))
        defer { client.stop() }

        let upKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey, streamSalt: hostSalt, viewerSalt: client.viewerSalt, streamId: streamId, direction: .up
        )
        let downKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey, streamSalt: hostSalt, viewerSalt: client.viewerSalt, streamId: streamId, direction: .down
        )
        let assembledFrames = Locked<[AssembledFrame]>([])
        XCTAssertTrue(openTestStream(client: client, hostPort: hostPort, streamId: streamId, hostSalt: hostSalt, sink: assembledFrames))

        let (pingRaw, clientAddr) = try XCTUnwrap(receiveDatagram(fd: hostFd, timeoutMs: 3000))
        let peer = LoopbackPeer(fd: hostFd, streamId: streamId, upKey: upKey, downKey: downKey, clientAddr: clientAddr)
        try verifyPongAndProbeAck(peer: peer, pingRaw: pingRaw)

        let expectedFrame = Data((0 ..< 4000).map { UInt8(($0 * 7 + 3) & 0xFF) })
        try sendVideoWithMissingShardAndVerifyAck(peer: peer, payload: expectedFrame)
        XCTAssertEqual(assembledFrames.get().first?.bytes, expectedFrame)

        try sendAudioIdleAndEnd(peer: peer)
        wait(for: [endExp], timeout: 5)
        XCTAssertEqual(endedReason.get(), .stopped)
        XCTAssertGreaterThanOrEqual(client.audioPlayer.ring.bufferedFrames, 120 + 240 + 240)
        if let stats = client.takeLatestStats() {
            XCTAssertTrue(stats.hasPicture)
            XCTAssertEqual(stats.width, 1920)
            XCTAssertEqual(stats.height, 1080)
            XCTAssertTrue(stats.videoBlocked)
        }
    }

    // MARK: - Helpers

    private func openTestStream(
        client: ScreenMediaClient,
        hostPort: UInt16,
        streamId: UInt32,
        hostSalt: Data,
        sink: Locked<[AssembledFrame]>
    ) -> Bool {
        let stream = ScreenStreamDto(
            id: streamId,
            port: Int(hostPort),
            salt: hexEncodeLower(hostSalt),
            viewerTag: client.expectedViewerTag,
            aead: MediaAead.chacha20Poly1305.rawValue,
            video: ScreenStreamVideoDto(codec: "h264", width: 1920, height: 1080, fps: 60),
            reportEveryFrames: 1
        )
        return client.openStream(
            hostIP: "127.0.0.1",
            stream: stream,
            videoEnabled: true,
            audioEnabled: true,
            enableAudioHardware: false,
            customVideoSink: { frame in
                sink.mutate { $0.append(frame) }
                return DecodedVideoEvent(
                    frame: frame.frame,
                    isKeyframe: frame.isKeyframe,
                    sendTimeUs: frame.sendTimeUs,
                    captureAgeUs: frame.captureAgeUs,
                    arrivalUs: frame.completedAtUs,
                    decodeUs: 800,
                    width: 1920,
                    height: 1080,
                    failed: false
                )
            }
        )
    }

    private func verifyPongAndProbeAck(peer: LoopbackPeer, pingRaw: Data) throws {
        let pingInner = try openUplink(pingRaw, key: peer.upKey, streamId: peer.streamId)
        XCTAssertEqual(pingInner.first, MediaMessageKind.ping)
        let pingSeq = pingInner.withUnsafeBytes { loadU32BE($0, at: 4) }
        let pingClientUs = pingInner.withUnsafeBytes { loadU64BE($0, at: 8) }

        try peer.sendDown(ScreenWire.encodePong(MediaPongPacket(
            seq: pingSeq,
            clientTimeUs: pingClientUs,
            hostReceiveUs: 5_000_000,
            hostSendUs: 5_000_200
        )))
        let probeToken = Data([1, 2, 3, 4, 5, 6, 7, 8])
        try peer.sendDown(ScreenWire.encodeProbe(probeId: 42, token: probeToken, datagramBytes: 1200))

        var sawProbeAck = false
        for _ in 0 ..< 10 {
            guard let (raw, _) = receiveDatagram(fd: peer.fd, timeoutMs: 1000) else { break }
            let inner = try openUplink(raw, key: peer.upKey, streamId: peer.streamId)
            if inner.first == MediaMessageKind.probeAck {
                XCTAssertEqual(inner.withUnsafeBytes { loadU16BE($0, at: 2) }, 42)
                XCTAssertEqual(inner.withUnsafeBytes { loadU16BE($0, at: 4) }, 1200)
                XCTAssertEqual(inner.subdata(in: 6 ..< 14), probeToken)
                sawProbeAck = true
                break
            }
        }
        XCTAssertTrue(sawProbeAck, "PROBE must elicit an immediate PROBE_ACK with exact wire byte length")
    }

    private func sendVideoWithMissingShardAndVerifyAck(peer: LoopbackPeer, payload: Data) throws {
        let plan = try XCTUnwrap(ShardPlan(frameBytes: payload.count, shardLimit: 1100))
        let shards = plan.flightShards(frame: payload, parityShards: 2)
        for (idx, shard) in shards.enumerated() where idx != 1 {
            let video = MediaVideoPacket(
                flags: MediaFlags.videoKeyframe,
                frame: 1,
                refFrame: 0,
                frameBytes: UInt32(payload.count),
                dataShards: UInt16(plan.dataShards),
                parityShards: 2,
                shard: UInt16(idx),
                sendTimeUs: 123_456,
                captureAgeUs: 2000,
                payload: Data(shard)
            )
            try peer.sendDown(ScreenWire.encodeVideo(video))
        }

        var ackedFrame1 = false
        for _ in 0 ..< 15 {
            guard let (raw, _) = receiveDatagram(fd: peer.fd, timeoutMs: 1000) else { break }
            let inner = try openUplink(raw, key: peer.upKey, streamId: peer.streamId)
            if inner.first == MediaMessageKind.report, let report = ScreenWire.parseReport(inner), report.ackFrame == 1 {
                XCTAssertEqual(report.echoSendTimeUs, 123_456)
                XCTAssertEqual(report.flags & MediaFlags.reportNeedKeyframe, 0)
                ackedFrame1 = true
                break
            }
        }
        XCTAssertTrue(ackedFrame1, "Cauchy RS recovery must assemble frame 1 and ack it in REPORT")
    }

    private func sendAudioIdleAndEnd(peer: LoopbackPeer) throws {
        let opusPackets = try OpusAudioToolboxProbeTests.tonePacketsHex.map(OpusAudioToolboxProbeTests.decodeHex)
        try peer.sendDown(ScreenWire.encodeAudio(MediaAudioPacket(
            flags: 0, seq: 1, sendTimeUs: 200_000, captureAgeUs: 500, primary: opusPackets[0], previous: nil
        )))
        try peer.sendDown(ScreenWire.encodeAudio(MediaAudioPacket(
            flags: MediaFlags.audioRedundant,
            seq: 3,
            sendTimeUs: 210_000,
            captureAgeUs: 500,
            primary: opusPackets[2],
            previous: opusPackets[1]
        )))
        try peer.sendDown(ScreenWire.encodeIdle(MediaIdlePacket(state: MediaFlags.idleBlocked, newestFrame: 1, sendTimeUs: 220_000)))
        try peer.sendDown(ScreenWire.encodeEnd(reason: ScreenEndReason.stopped.rawValue))
    }

    private func receiveDatagram(fd: Int32, timeoutMs: Int32) -> (Data, sockaddr_in)? {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard Darwin.poll(&pfd, 1, timeoutMs) > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: 2048)
        var sender = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let received = buffer.withUnsafeMutableBytes { raw in
            withUnsafeMutablePointer(to: &sender) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.recvfrom(fd, raw.baseAddress, raw.count, 0, sa, &len)
                }
            }
        }
        guard received > 0 else { return nil }
        return (Data(buffer.prefix(received)), sender)
    }

    private func openUplink(_ raw: Data, key: SymmetricKey, streamId: UInt32) throws -> Data {
        let opened = try MediaCrypto.open(aead: .chacha20Poly1305, key: key, datagram: raw)
        XCTAssertEqual(opened.header.streamId, streamId)
        return opened.plaintext
    }
}
