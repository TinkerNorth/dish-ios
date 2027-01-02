// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if LOCK_STATS
import AudioToolbox
import CryptoKit
import Darwin
import DishCore
import Foundation
import Synchronization
import XCTest
@testable import DishEngine

private final class ScreenRunCounters: Sendable {
    let reports = Atomic<UInt64>(0)
    let audioCallbacks = Atomic<UInt64>(0)
}

/// Lock-law verification run for the protocol 6 screen & sound media lane:
/// exercises `ScreenMediaClient` (`ThreadRole.mediaReceive`) with real
/// VideoToolbox H.264 decoding and `screenAudioRenderCallback`
/// (`ThreadRole.audioRender`) with real encrypted VIDEO shards, AUDIO 5 ms Opus
/// packets, and REPORT packets over loopback, verifying that:
/// - `.main` exercises the tracked `"screen.lifecycle"` lock (so an empty list
///   on hot roles proves zero locks rather than missing instrumentation), and
/// - BOTH hot roles (`mediaReceive` and `audioRender`) acquire ZERO tracked
///   locks and have ZERO blocking-under-lock or nested-lock edges.
@MainActor
struct LockLawScreenRun {
    let snapshot: LockStatsSnapshot
    let videoFramesDecoded: Int
    let audioCallbacksRun: Int
    let reportsReceived: Int

    private struct StreamFixture {
        let client: ScreenMediaClient
        let downKey: SymmetricKey
        let streamId: UInt32
    }

    static func run() throws -> LockLawScreenRun {
        let (hostFd, hostPort) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { Darwin.close(hostFd) }
        let opusPackets = try OpusAudioToolboxProbeTests.tonePacketsHex.map(OpusAudioToolboxProbeTests.decodeHex)
        let h264Frames = try VideoToolboxDecoderTests.encodeTwoH264AnnexBFrames(width: 320, height: 240)
        XCTAssertEqual(h264Frames.count, 2)

        resetLockStats()
        let fixture = try openClient(hostPort: hostPort)
        defer { fixture.client.stop() }

        let counters = ScreenRunCounters()
        let group = DispatchGroup()
        startLoopbackHost(
            fd: hostFd,
            streamId: fixture.streamId,
            downKey: fixture.downKey,
            h264Frames: h264Frames,
            opusPackets: opusPackets,
            counters: counters,
            group: group
        )
        startAudioRenderReader(ring: fixture.client.audioPlayer.ring, counters: counters, group: group)

        let deadline = Date().addingTimeInterval(30)
        while group.wait(timeout: .now()) == .timedOut, Date() < deadline {
            _ = fixture.client.takeLatestStats()
            _ = fixture.client.telemetrySnapshot()
            _ = fixture.client.frameMailbox.takeLatestFrame()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(group.wait(timeout: .now()), .success, "screen lock-law traffic finished")
        let decodedCount = Int(fixture.client.frameMailbox.framesPosted)
        fixture.client.stop()

        return LockLawScreenRun(
            snapshot: lockStatsSnapshot(),
            videoFramesDecoded: decodedCount,
            audioCallbacksRun: Int(counters.audioCallbacks.load(ordering: .acquiring)),
            reportsReceived: Int(counters.reports.load(ordering: .acquiring))
        )
    }

    private static func openClient(hostPort: UInt16) throws -> StreamFixture {
        let pairingKey = Data(repeating: 0x4B, count: 32)
        let hostSalt = Data(repeating: 0x7E, count: 16)
        let streamId: UInt32 = 0x55AA_1234
        let client = try XCTUnwrap(ScreenMediaClient(pairingKey: pairingKey))
        let downKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey,
            streamSalt: hostSalt,
            viewerSalt: client.viewerSalt,
            streamId: streamId,
            direction: .down
        )
        let stream = ScreenStreamDto(
            id: streamId,
            port: Int(hostPort),
            salt: hexEncodeLower(hostSalt),
            viewerTag: client.expectedViewerTag,
            aead: MediaAead.chacha20Poly1305.rawValue,
            video: ScreenStreamVideoDto(codec: "h264", width: 320, height: 240, fps: 60),
            reportEveryFrames: 1
        )
        XCTAssertTrue(client.openStream(
            hostIP: "127.0.0.1",
            stream: stream,
            videoEnabled: true,
            audioEnabled: true,
            enableAudioHardware: false
        ))
        return StreamFixture(client: client, downKey: downKey, streamId: streamId)
    }

    private static func startLoopbackHost(
        fd: Int32,
        streamId: UInt32,
        downKey: SymmetricKey,
        h264Frames: [Data],
        opusPackets: [Data],
        counters: ScreenRunCounters,
        group: DispatchGroup
    ) {
        group.enter()
        let thread = Thread {
            defer { group.leave() }
            guard let clientAddr = DataPlaneTestHelpers.receiveSender(fd: fd) else { return }
            var downNumber: UInt64 = 1

            let ctx = HostSendContext(
                fd: fd,
                clientAddr: clientAddr,
                streamId: streamId,
                downKey: downKey
            )
            for step in 1 ... UInt32(20) {
                let isKey = (step % 2) == 1
                let frameBytes = isKey ? h264Frames[0] : h264Frames[1]
                sendStep(
                    step: step,
                    isKeyframe: isKey,
                    frameBytes: frameBytes,
                    ctx: ctx,
                    opus: opusPackets[Int(step - 1) % opusPackets.count],
                    downNumber: &downNumber
                )
                if DataPlaneTestHelpers.receiveSender(fd: fd) != nil {
                    counters.reports.wrappingAdd(1, ordering: .relaxed)
                }
                Thread.sleep(forTimeInterval: 0.006)
            }
            for _ in 0 ..< 10 where DataPlaneTestHelpers.receiveSender(fd: fd) != nil {
                counters.reports.wrappingAdd(1, ordering: .relaxed)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private struct HostSendContext: Sendable {
        let fd: Int32
        let clientAddr: sockaddr_in
        let streamId: UInt32
        let downKey: SymmetricKey
    }

    private nonisolated static func sendStep(
        step: UInt32,
        isKeyframe: Bool,
        frameBytes: Data,
        ctx: HostSendContext,
        opus: Data,
        downNumber: inout UInt64
    ) {
        guard let plan = ShardPlan(frameBytes: frameBytes.count, shardLimit: 1100) else { return }
        let shards = plan.flightShards(frame: frameBytes, parityShards: 1)
        for (shardIdx, shard) in shards.enumerated() {
            let pkt = MediaVideoPacket(
                flags: isKeyframe ? MediaFlags.videoKeyframe : 0,
                capture10us: 55,
                frame: step,
                refFrame: isKeyframe ? 0 : step - 1,
                frameBytes: UInt32(frameBytes.count),
                dataShards: UInt16(plan.dataShards),
                parityShards: 1,
                shard: UInt16(shardIdx),
                encode10us: 95,
                sendTimeUs: step * 16000,
                captureAgeUs: 1800,
                payload: Data(shard)
            )
            if let dg = try? MediaCrypto.seal(
                aead: .chacha20Poly1305,
                key: ctx.downKey,
                streamId: ctx.streamId,
                packetNumber: downNumber,
                plaintext: ScreenWire.encodeVideo(pkt)
            ) {
                downNumber += 1
                _ = DataPlaneTestHelpers.send(dg, from: ctx.fd, to: ctx.clientAddr)
            }
        }
        sendCursorPacket(step: step, ctx: ctx, downNumber: &downNumber)
        let audio = MediaAudioPacket(flags: 0, seq: step, sendTimeUs: step * 5000, captureAgeUs: 500, primary: opus, previous: nil)
        if let dg = try? MediaCrypto.seal(
            aead: .chacha20Poly1305,
            key: ctx.downKey,
            streamId: ctx.streamId,
            packetNumber: downNumber,
            plaintext: ScreenWire.encodeAudio(audio)
        ) {
            downNumber += 1
            _ = DataPlaneTestHelpers.send(dg, from: ctx.fd, to: ctx.clientAddr)
        }
    }

    private nonisolated static func sendCursorPacket(step: UInt32, ctx: HostSendContext, downNumber: inout UInt64) {
        let cursor = MediaCursorPacket(
            flags: MediaFlags.cursorVisible,
            shapeGen: 1,
            x: Int16(step),
            y: Int16(step),
            hotspotX: 0,
            hotspotY: 0
        )
        if let dg = try? MediaCrypto.seal(
            aead: .chacha20Poly1305,
            key: ctx.downKey,
            streamId: ctx.streamId,
            packetNumber: downNumber,
            plaintext: ScreenWire.encodeCursor(cursor)
        ) {
            downNumber += 1
            _ = DataPlaneTestHelpers.send(dg, from: ctx.fd, to: ctx.clientAddr)
        }
    }

    private static func startAudioRenderReader(ring: AudioRingBuffer, counters: ScreenRunCounters, group: DispatchGroup) {
        group.enter()
        let thread = Thread {
            defer { group.leave() }
            var pcm = [Float](repeating: 0, count: 240 * 2)
            for _ in 0 ..< 60 {
                let status = pcm.withUnsafeMutableBytes { raw -> OSStatus in
                    var list = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
                    )
                    return ScreenAudioPlayer.invokeRenderCallbackForTesting(ring: ring, frameCount: 240, bufferList: &list)
                }
                if status == noErr {
                    counters.audioCallbacks.wrappingAdd(1, ordering: .relaxed)
                }
                Thread.sleep(forTimeInterval: 0.003)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }
}
#endif
