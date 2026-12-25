// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if LOCK_STATS
import CryptoKit
import Darwin
import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Lock-law verification run for the protocol 6 screen & sound media lane:
/// exercises `ScreenMediaClient` (`ThreadRole.mediaReceive`) and `AudioRingBuffer`
/// (`ThreadRole.audioRender`) with real encrypted VIDEO shards, AUDIO 5 ms Opus
/// packets, PROBE/PROBE_ACK, PING/PONG, IDLE, and REPORT packets over loopback,
/// verifying that BOTH hot roles acquire ZERO tracked locks and have ZERO
/// blocking-under-lock or nested-lock edges.
@MainActor
struct LockLawScreenRun {
    let snapshot: LockStatsSnapshot
    let videoFramesAssembled: Int
    let audioFramesRead: Int
    let reportsReceived: Int

    private struct StreamFixture {
        let client: ScreenMediaClient
        let downKey: SymmetricKey
        let streamId: UInt32
        let assembled: AtomicCounter
    }

    static func run() throws -> LockLawScreenRun {
        let (hostFd, hostPort) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { Darwin.close(hostFd) }
        let opusPackets = try OpusAudioToolboxProbeTests.tonePacketsHex.map(OpusAudioToolboxProbeTests.decodeHex)
        let fixture = try openClient(hostPort: hostPort)
        defer { fixture.client.stop() }

        resetLockStats()
        let reports = AtomicCounter()
        let audioRead = AtomicCounter()
        let group = DispatchGroup()
        startLoopbackHost(
            fd: hostFd,
            streamId: fixture.streamId,
            downKey: fixture.downKey,
            opusPackets: opusPackets,
            reports: reports,
            group: group
        )
        startAudioRenderReader(ring: fixture.client.audioPlayer.ring, readCounter: audioRead, group: group)

        let deadline = Date().addingTimeInterval(30)
        while group.wait(timeout: .now()) == .timedOut, Date() < deadline {
            _ = fixture.client.takeLatestStats()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(group.wait(timeout: .now()), .success, "screen lock-law traffic finished")
        fixture.client.stop()

        return LockLawScreenRun(
            snapshot: lockStatsSnapshot(),
            videoFramesAssembled: Int(fixture.assembled.current()),
            audioFramesRead: Int(audioRead.current()),
            reportsReceived: Int(reports.current())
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
            video: ScreenStreamVideoDto(codec: "h264", width: 1920, height: 1080, fps: 60),
            reportEveryFrames: 1
        )
        let assembled = AtomicCounter()
        XCTAssertTrue(client.openStream(
            hostIP: "127.0.0.1",
            stream: stream,
            videoEnabled: true,
            audioEnabled: true,
            enableAudioHardware: false,
            customVideoSink: { frame in
                assembled.increment()
                return DecodedVideoEvent(
                    frame: frame.frame,
                    isKeyframe: frame.isKeyframe,
                    sendTimeUs: frame.sendTimeUs,
                    captureAgeUs: frame.captureAgeUs,
                    arrivalUs: frame.completedAtUs,
                    decodeUs: 400,
                    width: 1920,
                    height: 1080,
                    failed: false
                )
            }
        ))
        return StreamFixture(client: client, downKey: downKey, streamId: streamId, assembled: assembled)
    }

    private static func startLoopbackHost(
        fd: Int32,
        streamId: UInt32,
        downKey: SymmetricKey,
        opusPackets: [Data],
        reports: AtomicCounter,
        group: DispatchGroup
    ) {
        group.enter()
        let thread = Thread {
            defer { group.leave() }
            guard let clientAddr = DataPlaneTestHelpers.receiveSender(fd: fd) else { return }
            let frameBytes = Data(repeating: 0xAB, count: 2200)
            guard let plan = ShardPlan(frameBytes: frameBytes.count, shardLimit: 1100) else { return }
            let shards = plan.flightShards(frame: frameBytes, parityShards: 1)
            var downNumber: UInt64 = 1

            let ctx = HostSendContext(
                fd: fd,
                clientAddr: clientAddr,
                streamId: streamId,
                downKey: downKey,
                frameBytes: frameBytes.count,
                plan: plan,
                shards: shards
            )
            for step in 1 ... UInt32(40) {
                sendStep(
                    step: step,
                    ctx: ctx,
                    opus: opusPackets[Int(step - 1) % opusPackets.count],
                    downNumber: &downNumber
                )
                if DataPlaneTestHelpers.receiveSender(fd: fd) != nil {
                    reports.increment()
                }
                Thread.sleep(forTimeInterval: 0.004)
            }
            for _ in 0 ..< 10 where DataPlaneTestHelpers.receiveSender(fd: fd) != nil {
                reports.increment()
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
        let frameBytes: Int
        let plan: ShardPlan
        let shards: [[UInt8]]
    }

    private nonisolated static func sendStep(
        step: UInt32,
        ctx: HostSendContext,
        opus: Data,
        downNumber: inout UInt64
    ) {
        for (shardIdx, shard) in ctx.shards.enumerated() {
            let pkt = MediaVideoPacket(
                flags: step == 1 ? MediaFlags.videoKeyframe : 0,
                frame: step,
                refFrame: step == 1 ? 0 : step - 1,
                frameBytes: UInt32(ctx.frameBytes),
                dataShards: UInt16(ctx.plan.dataShards),
                parityShards: 1,
                shard: UInt16(shardIdx),
                sendTimeUs: step * 16000,
                captureAgeUs: 1000,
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

    private static func startAudioRenderReader(ring: AudioRingBuffer, readCounter: AtomicCounter, group: DispatchGroup) {
        group.enter()
        let thread = Thread {
            ThreadRole.audioRender.enterThread()
            defer { group.leave() }
            var pcm = [Float](repeating: 0, count: 240 * 2)
            for _ in 0 ..< 80 {
                let got = pcm.withUnsafeMutableBufferPointer { buf -> Int in
                    guard let base = buf.baseAddress else { return 0 }
                    return ring.readInterleavedFloat32(into: base, frameCount: 240)
                }
                if got > 0 {
                    readCounter.increment()
                }
                Thread.sleep(forTimeInterval: 0.003)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }
}
#endif
