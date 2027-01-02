// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if LOCK_STATS
import AudioToolbox
import Darwin
import DishCore
import Foundation
import Synchronization
import XCTest
@testable import DishEngine

private final class MoonlightMediaRunCounters: Sendable {
    let renderConsumed = Atomic<UInt64>(0)
    let audioCallbacks = Atomic<UInt64>(0)
    let renderRunning = Atomic<Bool>(true)
}

/// Lock-law verification run for the clean-room Moonlight RTP video/audio
/// receiver (`MoonlightMediaReceiver`) AND the off-main RT presentation role
/// (`ThreadRole.render`), verifying ZERO tracked locks and ZERO blocking edges
/// across `.mediaReceive`, `.videoDecode`, `.audioRender`, and `.render`.
@MainActor
struct LockLawMoonlightMediaRun {
    let snapshot: LockStatsSnapshot
    let videoFramesDecoded: Int
    let renderFramesConsumed: Int
    let audioCallbacksRun: Int

    static func run() throws -> LockLawMoonlightMediaRun {
        let (videoHostFd, videoPort) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { Darwin.close(videoHostFd) }
        let (audioHostFd, audioPort) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { Darwin.close(audioHostFd) }

        let opusPackets = try OpusAudioToolboxProbeTests.tonePacketsHex.map(OpusAudioToolboxProbeTests.decodeHex)
        let h264Frames = try VideoToolboxDecoderTests.encodeTwoH264AnnexBFrames(width: 320, height: 240)
        XCTAssertEqual(h264Frames.count, 2)

        resetLockStats()
        let receiver = MoonlightMediaReceiver()
        let config = MoonlightMediaConfig(
            hostIp: "127.0.0.1",
            videoPort: videoPort,
            audioPort: audioPort,
            videoCodec: .h264,
            audioChannels: 2,
            enableAudioHardware: false
        )
        XCTAssertTrue(receiver.start(config: config))
        defer { receiver.stop() }

        let counters = MoonlightMediaRunCounters()
        let group = DispatchGroup()
        startLoopbackMoonlightHost(
            videoFd: videoHostFd,
            audioFd: audioHostFd,
            h264Frames: h264Frames,
            opusPackets: opusPackets,
            group: group
        )
        startRenderRoleConsumer(source: receiver.frameSource, counters: counters, group: group)
        startAudioRenderProbe(counters: counters, group: group)
        waitForDecodedFrames(receiver: receiver, minFrames: 6)
        counters.renderRunning.store(false, ordering: .releasing)
        receiver.frameMailbox.signalRenderWake()
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success, "Moonlight media lock-law run finished")

        let decodedCount = Int(receiver.frameMailbox.framesPosted)
        receiver.stop()
        return LockLawMoonlightMediaRun(
            snapshot: lockStatsSnapshot(),
            videoFramesDecoded: decodedCount,
            renderFramesConsumed: Int(counters.renderConsumed.load(ordering: .acquiring)),
            audioCallbacksRun: Int(counters.audioCallbacks.load(ordering: .acquiring))
        )
    }

    private static func waitForDecodedFrames(receiver: MoonlightMediaReceiver, minFrames: UInt64) {
        let deadline = Date().addingTimeInterval(30)
        while receiver.frameMailbox.framesPosted < minFrames, Date() < deadline {
            _ = receiver.formatDescriptionMailbox.takeLatest()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private static func startLoopbackMoonlightHost(
        videoFd: Int32,
        audioFd: Int32,
        h264Frames: [Data],
        opusPackets: [Data],
        group: DispatchGroup
    ) {
        group.enter()
        let thread = Thread {
            defer { group.leave() }
            guard let videoClient = DataPlaneTestHelpers.receiveSender(fd: videoFd) else { return }
            let audioClient = DataPlaneTestHelpers.receiveSender(fd: audioFd)
            for step in 1 ... UInt32(16) {
                let isKey = (step % 2) == 1
                let annexB = isKey ? h264Frames[0] : h264Frames[1]
                for pkt in makeMoonlightVideoPackets(frameIndex: step, isKeyframe: isKey, annexB: annexB) {
                    _ = DataPlaneTestHelpers.send(pkt, from: videoFd, to: videoClient)
                }
                if let audioClient {
                    let opus = opusPackets[Int(step - 1) % opusPackets.count]
                    let audioPkt = makeMoonlightAudioPacket(seq: UInt16(step), payload: opus)
                    _ = DataPlaneTestHelpers.send(audioPkt, from: audioFd, to: audioClient)
                }
                Thread.sleep(forTimeInterval: 0.008)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private static func startRenderRoleConsumer(
        source: PictureFrameSource,
        counters: MoonlightMediaRunCounters,
        group: DispatchGroup
    ) {
        group.enter()
        let thread = Thread {
            ThreadRole.render.enterThread()
            defer { group.leave() }
            var pfd = pollfd(fd: source.frames.renderWakeReadFd, events: Int16(POLLIN), revents: 0)
            while counters.renderRunning.load(ordering: .acquiring) {
                if Darwin.poll(&pfd, 1, 10) > 0 {
                    source.frames.drainRenderWakePipe()
                }
                if source.frames.takeLatestFrame() != nil {
                    counters.renderConsumed.wrappingAdd(1, ordering: .relaxed)
                }
                _ = source.cursor.readState()
                _ = source.cursor.takePendingBitmap()
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private static func startAudioRenderProbe(counters: MoonlightMediaRunCounters, group: DispatchGroup) {
        group.enter()
        let ring = AudioRingBuffer(channels: 2, driftResamplingEnabled: true)
        let tone = [Float](repeating: 0.1, count: 240 * 2)
        tone.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                for _ in 0 ..< 4 {
                    _ = ring.writeInterleavedFloat32(base, frameCount: 240)
                }
            }
        }
        let thread = Thread {
            defer { group.leave() }
            var pcm = [Float](repeating: 0, count: 240 * 2)
            for _ in 0 ..< 20 {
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

    private nonisolated static func makeMoonlightVideoPackets(frameIndex: UInt32, isKeyframe: Bool, annexB: Data) -> [Data] {
        var framePayload = Data(count: 8 + annexB.count)
        framePayload[0] = 0x01
        framePayload[4] = isKeyframe ? 0x02 : 0x01
        framePayload.replaceSubrange(8 ..< (8 + annexB.count), with: annexB)
        let chunkLimit = 1200
        let totalShards = max(1, (framePayload.count + chunkLimit - 1) / chunkLimit)
        let lastLen = UInt16(framePayload.count - (totalShards - 1) * chunkLimit)
        framePayload[1] = UInt8(truncatingIfNeeded: lastLen)
        framePayload[2] = UInt8(truncatingIfNeeded: lastLen >> 8)

        var packets: [Data] = []
        for idx in 0 ..< totalShards {
            let start = idx * chunkLimit
            let end = min(start + chunkLimit, framePayload.count)
            let chunk = framePayload[start ..< end]
            var pkt = Data(count: 12 + 16 + chunk.count)
            pkt[0] = 0x80
            pkt[1] = 96
            pkt[16] = UInt8(truncatingIfNeeded: frameIndex)
            pkt[17] = UInt8(truncatingIfNeeded: frameIndex >> 8)
            pkt[18] = UInt8(truncatingIfNeeded: frameIndex >> 16)
            pkt[19] = UInt8(truncatingIfNeeded: frameIndex >> 24)
            var flags: UInt8 = MoonlightVideoPacket.flagContainsPicData
            if idx == 0 {
                flags |= MoonlightVideoPacket.flagStartOfFrame
            }
            if idx == totalShards - 1 {
                flags |= MoonlightVideoPacket.flagEndOfFrame
            }
            pkt[20] = flags
            let fecInfo = UInt32(totalShards << 22) | UInt32(idx << 12)
            pkt[24] = UInt8(truncatingIfNeeded: fecInfo)
            pkt[25] = UInt8(truncatingIfNeeded: fecInfo >> 8)
            pkt[26] = UInt8(truncatingIfNeeded: fecInfo >> 16)
            pkt[27] = UInt8(truncatingIfNeeded: fecInfo >> 24)
            pkt.replaceSubrange(28 ..< pkt.count, with: chunk)
            packets.append(pkt)
        }
        return packets
    }

    private nonisolated static func makeMoonlightAudioPacket(seq: UInt16, payload: Data) -> Data {
        var pkt = Data(count: 12 + payload.count)
        pkt[0] = 0x80
        pkt[1] = MoonlightAudioPacket.opusPayloadType
        pkt[2] = UInt8(seq >> 8)
        pkt[3] = UInt8(seq & 0xFF)
        pkt.replaceSubrange(12 ..< pkt.count, with: payload)
        return pkt
    }
}
#endif
