// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Regression tests for `ScreenMediaClient` codec/port validation (Findings #1, #11),
/// dynamic media toggling (Finding #2), stream replacement (Finding #3),
/// lifecycle `deinit`/stop safety (Finding #6), and REPORT / packet-zero rules (Finding #11).
final class ScreenMediaClientRegressionTests: XCTestCase {

    func testUnknownCodecAndInvalidPortRejectedWhileReplacementAndToggleSucceed() throws {
        let key = Data(repeating: 0x3B, count: 32)
        let client = try XCTUnwrap(ScreenMediaClient(pairingKey: key))
        defer { client.stop() }

        let badCodec = makeStream(id: 8, port: 9880, tag: client.expectedViewerTag, codec: "h265")
        XCTAssertFalse(client.openStream(
            hostIP: "127.0.0.1",
            stream: badCodec,
            videoEnabled: true,
            audioEnabled: false,
            enableAudioHardware: false
        ))

        let badPort = makeStream(id: 9, port: 0, tag: client.expectedViewerTag, codec: "hevc")
        XCTAssertFalse(client.openStream(
            hostIP: "127.0.0.1",
            stream: badPort,
            videoEnabled: true,
            audioEnabled: false,
            enableAudioHardware: false
        ))

        let first = makeStream(id: 10, port: 9880, tag: client.expectedViewerTag, codec: "hevc")
        XCTAssertTrue(client.openStream(
            hostIP: "127.0.0.1",
            stream: first,
            videoEnabled: true,
            audioEnabled: false,
            enableAudioHardware: false,
            customVideoSink: { _ in nil }
        ))
        let replacement = makeStream(id: 11, port: 9880, tag: client.expectedViewerTag, codec: "hevc")
        XCTAssertTrue(client.openStream(
            hostIP: "127.0.0.1",
            stream: replacement,
            videoEnabled: true,
            audioEnabled: false,
            enableAudioHardware: false,
            customVideoSink: { _ in nil }
        ))
        XCTAssertTrue(client.updateMedia(stream: replacement, videoEnabled: false, audioEnabled: true, enableAudioHardware: false))
        XCTAssertTrue(client.audioPlayer.isRunning)
        XCTAssertTrue(client.updateMedia(stream: replacement, videoEnabled: true, audioEnabled: false, enableAudioHardware: false))
        XCTAssertFalse(client.audioPlayer.isRunning)
    }

    func testScreenStreamVideoDtoDecodesChromaAndMediaClientDetectsChromaChange() throws {
        let json = """
        {"codec":"hevc","width":1920,"height":1080,"fps":60,"hdr":"sdr","chroma":"444"}
        """
        let dto = try JSONDecoder().decode(ScreenStreamVideoDto.self, from: Data(json.utf8))
        XCTAssertEqual(dto.chroma, "444")
        XCTAssertTrue(dto.isChroma444)

        let key = Data(repeating: 0x33, count: 32)
        let client = try XCTUnwrap(ScreenMediaClient(pairingKey: key))
        defer { client.stop() }
        let saltHex = String(repeating: "11", count: 16)
        let stream420 = ScreenStreamDto(
            id: 7,
            port: 9880,
            salt: saltHex,
            viewerTag: client.expectedViewerTag,
            aead: MediaAead.chacha20Poly1305.rawValue,
            video: ScreenStreamVideoDto(codec: "hevc", width: 1920, height: 1080, fps: 60, chroma: "420")
        )
        XCTAssertTrue(client.openStream(
            hostIP: "127.0.0.1",
            stream: stream420,
            videoEnabled: true,
            audioEnabled: false,
            enableAudioHardware: false,
            customVideoSink: { _ in nil }
        ))
        let stream444 = ScreenStreamDto(
            id: 7,
            port: 9880,
            salt: saltHex,
            viewerTag: client.expectedViewerTag,
            aead: MediaAead.chacha20Poly1305.rawValue,
            video: ScreenStreamVideoDto(codec: "hevc", width: 1920, height: 1080, fps: 60, chroma: "444")
        )
        XCTAssertTrue(client.updateMedia(stream: stream444, videoEnabled: true, audioEnabled: false, enableAudioHardware: false))
        let postedChroma = client.lifecycle.withLock(\.activeChroma)
        XCTAssertEqual(postedChroma, "444")
    }

    func testRapidDeinitAndConcurrentStopNeverDeadlock() throws {
        let key = Data(repeating: 0x44, count: 32)
        for index in UInt32(1) ... UInt32(20) {
            let client = try XCTUnwrap(ScreenMediaClient(pairingKey: key))
            let stream = makeStream(id: index, port: 9880, tag: client.expectedViewerTag, codec: "hevc")
            _ = client.openStream(
                hostIP: "127.0.0.1",
                stream: stream,
                videoEnabled: true,
                audioEnabled: true,
                enableAudioHardware: false,
                customVideoSink: { _ in nil }
            )
            if index.isMultiple(of: 2) {
                client.stop()
            }
        }
    }

    func testUplinkStartsAtZeroAudioUpdatesEchoAndPathDelayNeverSetsBehindFlag() throws {
        let (hostFd, hostPort) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { Darwin.close(hostFd) }

        let pairingKey = Data(repeating: 0x6A, count: 32)
        let hostSalt = Data((0 ..< 16).map { UInt8($0 + 5) })
        let streamId: UInt32 = 0x2233_4455
        let client = try XCTUnwrap(ScreenMediaClient(pairingKey: pairingKey))
        defer { client.stop() }

        let upKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey, streamSalt: hostSalt, viewerSalt: client.viewerSalt, streamId: streamId, direction: .up
        )
        let downKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey, streamSalt: hostSalt, viewerSalt: client.viewerSalt, streamId: streamId, direction: .down
        )
        let stream = makeStream(
            id: streamId,
            port: Int(hostPort),
            tag: client.expectedViewerTag,
            codec: "hevc",
            salt: hexEncodeLower(hostSalt)
        )
        XCTAssertTrue(openEchoTestStream(client: client, stream: stream))

        let (firstRaw, clientAddr) = try XCTUnwrap(receiveDatagram(fd: hostFd, timeoutMs: 3000))
        let firstOpened = try MediaCrypto.open(aead: .chacha20Poly1305, key: upKey, datagram: firstRaw)
        XCTAssertEqual(firstOpened.header.packetNumber, 0, "uplink packet numbering must start at 0")

        try sendPathDelayAndAudioBurst(fd: hostFd, to: clientAddr, key: downKey, streamId: streamId)
        XCTAssertTrue(try waitForAudioEchoWithoutBehind(fd: hostFd, upKey: upKey, streamId: streamId))
    }

    // MARK: - Helpers

    private func sendPathDelayAndAudioBurst(
        fd: Int32,
        to clientAddr: sockaddr_in,
        key: SymmetricKey,
        streamId: UInt32
    ) throws {
        var downSeq: UInt64 = 0
        try sendPacket(
            makeSmallVideo(frame: 1, ref: 0, key: true, sendUs: 1_000_000),
            fd: fd,
            to: clientAddr,
            key: key,
            streamId: streamId,
            seq: &downSeq
        )
        Thread.sleep(forTimeInterval: 0.05)
        try sendPacket(
            makeSmallVideo(frame: 2, ref: 1, key: false, sendUs: 1_001_000),
            fd: fd,
            to: clientAddr,
            key: key,
            streamId: streamId,
            seq: &downSeq
        )
        let opusPackets = try OpusAudioToolboxProbeTests.tonePacketsHex.map(OpusAudioToolboxProbeTests.decodeHex)
        let audio = ScreenWire.encodeAudio(MediaAudioPacket(
            flags: 0,
            seq: 1,
            sendTimeUs: 1_999_000,
            captureAgeUs: 200,
            primary: opusPackets[0],
            previous: nil
        ))
        try sendPacket(audio, fd: fd, to: clientAddr, key: key, streamId: streamId, seq: &downSeq)
    }

    private func makeStream(
        id: UInt32,
        port: Int,
        tag: String,
        codec: String,
        salt: String = String(repeating: "ab", count: 16)
    ) -> ScreenStreamDto {
        ScreenStreamDto(
            id: id,
            port: port,
            salt: salt,
            viewerTag: tag,
            aead: MediaAead.chacha20Poly1305.rawValue,
            video: ScreenStreamVideoDto(codec: codec, width: 1920, height: 1080, fps: 60),
            reportEveryFrames: 1
        )
    }

    private func openEchoTestStream(client: ScreenMediaClient, stream: ScreenStreamDto) -> Bool {
        client.openStream(
            hostIP: "127.0.0.1",
            stream: stream,
            videoEnabled: true,
            audioEnabled: true,
            enableAudioHardware: false,
            customVideoSink: { frame in
                DecodedVideoEvent(
                    frame: frame.frame,
                    isKeyframe: frame.isKeyframe,
                    sendTimeUs: frame.sendTimeUs,
                    captureAgeUs: frame.captureAgeUs,
                    arrivalUs: frame.completedAtUs,
                    decodeUs: 200,
                    width: 1920,
                    height: 1080,
                    failed: false
                )
            }
        )
    }

    private func makeSmallVideo(frame: UInt32, ref: UInt32, key: Bool, sendUs: UInt32) -> Data {
        ScreenWire.encodeVideo(MediaVideoPacket(
            flags: key ? MediaFlags.videoKeyframe : 0,
            frame: frame,
            refFrame: ref,
            frameBytes: 100,
            dataShards: 1,
            parityShards: 0,
            shard: 0,
            sendTimeUs: sendUs,
            captureAgeUs: 500,
            payload: Data(repeating: UInt8(frame), count: 100)
        ))
    }

    private func sendPacket(
        _ inner: Data,
        fd: Int32,
        to addr: sockaddr_in,
        key: SymmetricKey,
        streamId: UInt32,
        seq: inout UInt64
    ) throws {
        let dg = try MediaCrypto.seal(aead: .chacha20Poly1305, key: key, streamId: streamId, packetNumber: seq, plaintext: inner)
        seq += 1
        XCTAssertTrue(DataPlaneTestHelpers.send(dg, from: fd, to: addr))
    }

    private func waitForAudioEchoWithoutBehind(fd: Int32, upKey: SymmetricKey, streamId: UInt32) throws -> Bool {
        for _ in 0 ..< 20 {
            guard let (raw, _) = receiveDatagram(fd: fd, timeoutMs: 1000) else { break }
            let opened = try MediaCrypto.open(aead: .chacha20Poly1305, key: upKey, datagram: raw)
            XCTAssertEqual(opened.header.streamId, streamId)
            if opened.plaintext.first == MediaMessageKind.report, let report = ScreenWire.parseReport(opened.plaintext) {
                XCTAssertEqual(report.flags & MediaFlags.reportBehind, 0, "path delay alone must NEVER set BEHIND flag")
                if report.echoSendTimeUs == 1_999_000 {
                    return true
                }
            }
        }
        return false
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
}
