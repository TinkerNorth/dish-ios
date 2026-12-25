// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

/// Regression tests for `FrameStore` validation/caps/overflow safety
/// (Findings #4, #5), `WindowedMinimum` ring-buffer bounds (Finding #16),
/// and zero-allocation `ScreenWire` uplink writers (Finding #16).
final class ScreenCoreRegressionTests: XCTestCase {

    func testFrameStoreRejectsConflictingHeadersAndOutOfRangeShardWithoutTrapping() {
        var store = FrameStore()
        let first = makeVideo(frame: 5, refFrame: 0, keyframe: true, frameBytes: 2000, dataShards: 2, shard: 0, fill: 0x11, len: 1000)
        XCTAssertEqual(store.ingestVideo(first, arrivalUs: 1000), [])

        // Conflicting frameBytes/dataShards/shard (previously trapped GF256.parityCoefficient).
        let conflict = makeVideo(
            frame: 5,
            refFrame: 0,
            keyframe: true,
            frameBytes: 4_000_000,
            dataShards: 4096,
            shard: 7296,
            fill: 0x22,
            len: 977
        )
        XCTAssertEqual(store.ingestVideo(conflict, arrivalUs: 1100), [])

        // Conflicting refFrame/isKeyframe rejected too.
        let wrongFlags = makeVideo(frame: 5, refFrame: 4, keyframe: false, frameBytes: 2000, dataShards: 2, shard: 1, fill: 0x33, len: 1000)
        XCTAssertEqual(store.ingestVideo(wrongFlags, arrivalUs: 1200), [])

        // Out-of-range shard on a brand-new frame rejected cleanly.
        let badShard = makeVideo(frame: 6, refFrame: 0, keyframe: true, frameBytes: 1000, dataShards: 1, shard: 300, fill: 0x44, len: 1000)
        XCTAssertEqual(store.ingestVideo(badShard, arrivalUs: 1300), [])
        XCTAssertEqual(store.bufferedFrameCount, 1)

        // Legitimate shard 1 still completes frame 5 via zero-loss fast path.
        let second = makeVideo(frame: 5, refFrame: 0, keyframe: true, frameBytes: 2000, dataShards: 2, shard: 1, fill: 0x55, len: 1000)
        let assembled = store.ingestVideo(second, arrivalUs: 1400)
        XCTAssertEqual(assembled.count, 1)
        XCTAssertEqual(assembled.first?.bytes, Data(repeating: 0x11, count: 1000) + Data(repeating: 0x55, count: 1000))
    }

    func testFrameStoreEnforcesMaxFrameBytesAndSlotBudget() {
        var store = FrameStore(maxFrameBytes: 4096)
        let oversized = makeVideo(frame: 1, refFrame: 0, keyframe: true, frameBytes: 5000, dataShards: 5, shard: 0, fill: 0xAA, len: 1000)
        XCTAssertEqual(store.ingestVideo(oversized, arrivalUs: 1000), [])
        XCTAssertEqual(store.bufferedFrameCount, 0)

        for frame in UInt32(1) ... UInt32(40) {
            let partial = makeVideo(
                frame: frame,
                refFrame: frame - 1,
                keyframe: false,
                frameBytes: 2000,
                dataShards: 2,
                shard: 0,
                fill: 0xBB,
                len: 1000
            )
            _ = store.ingestVideo(partial, arrivalUs: UInt64(frame) * 1000)
        }
        XCTAssertLessThanOrEqual(store.bufferedFrameCount, FrameStore.maxBufferedFrames)
        XCTAssertLessThanOrEqual(store.bufferedByteCount, FrameStore.maxBufferedBytes)
    }

    func testFrameStoreHandlesUInt32MaxWithoutHangOrOverflowAndPrunesSubmitted() {
        var store = FrameStore()
        // IDLE with newestFrame == UInt32.max must not spin 4.29B times or overflow.
        store.ingestIdle(MediaIdlePacket(state: 0, newestFrame: UInt32.max, sendTimeUs: 50000), arrivalUs: 50000)
        _ = store.lateGap(nowUs: 60000)

        let maxKf = makeVideo(
            frame: UInt32.max,
            refFrame: 0,
            keyframe: true,
            frameBytes: 500,
            dataShards: 1,
            shard: 0,
            fill: 0xCC,
            len: 500
        )
        let emitted = store.ingestVideo(maxKf, arrivalUs: 70000)
        XCTAssertEqual(emitted.map(\.frame), [UInt32.max])
        store.markPictureDecoded(frame: UInt32.max, isKeyframe: true)
        XCTAssertNil(store.lateGap(nowUs: 80000))
        store.ingestIdle(MediaIdlePacket(state: 0, newestFrame: UInt32.max, sendTimeUs: 80000), arrivalUs: 80000)

        // Sequential frames prune submittedFrames below ackFrame - 64.
        var seqStore = FrameStore()
        for frame in UInt32(1) ... UInt32(150) {
            let pkt = makeVideo(
                frame: frame,
                refFrame: frame == 1 ? 0 : frame - 1,
                keyframe: frame == 1,
                frameBytes: 100,
                dataShards: 1,
                shard: 0,
                fill: 0x01,
                len: 100
            )
            _ = seqStore.ingestVideo(pkt, arrivalUs: UInt64(frame) * 1000)
            seqStore.markPictureDecoded(frame: frame, isKeyframe: frame == 1)
        }
        XCTAssertLessThanOrEqual(seqStore.trackedSubmittedCount, 65)
    }

    func testWindowedMinimumRingBufferStaysBoundedUnderAdversarialDeltas() {
        var detector = WindowedMinimum()
        for step in 0 ..< 20000 {
            let arrival = UInt64(step) * 400
            let send = UInt32(truncatingIfNeeded: 20_000_000 - step * 200)
            _ = detector.observe(arrivalUs: arrival, sendTimeUs: send, frameIntervalUs: 16667)
        }
        XCTAssertLessThanOrEqual(detector.bufferedSampleCount, WindowedMinimum.maxSamples)
    }

    func testZeroAllocationScreenWireWritersMatchDataEncoders() {
        let token = Data([1, 2, 3, 4, 5, 6, 7, 8])
        let report = MediaReportPacket(
            flags: MediaFlags.reportGap | MediaFlags.reportBehind | MediaFlags.reportNeedKeyframe,
            ackFrame: 12,
            ackMask: 0x1F,
            highestFrame: 15,
            highestPacket: 99,
            receivedPackets: 95,
            echoSendTimeUs: 1000,
            echoArrivalUs: 2000,
            holdUs: 50,
            maxLossRun: 2,
            pipelineUs: 900,
            decode10us: 120,
            timing: [MediaReportTiming(frame: 12, firstArrivalUs: 1500, spanUs: 400, packets: 4)],
            gapFrame: 13,
            needed: [1, 2]
        )
        var pingBuf = [UInt8](repeating: 0xFF, count: 32)
        let pingLen = pingBuf.withUnsafeMutableBytes { ScreenWire.writePing(seq: 7, clientTimeUs: 123_456, into: $0) }
        XCTAssertEqual(Data(pingBuf.prefix(pingLen)), ScreenWire.encodePing(seq: 7, clientTimeUs: 123_456))

        var ackBuf = [UInt8](repeating: 0xFF, count: 32)
        let ackLen = ackBuf.withUnsafeMutableBytes { ScreenWire.writeProbeAck(probeId: 9, datagramBytes: 1472, token: token, into: $0) }
        XCTAssertEqual(Data(ackBuf.prefix(ackLen)), ScreenWire.encodeProbeAck(probeId: 9, datagramBytes: 1472, token: token))

        var repBuf = [UInt8](repeating: 0xFF, count: 256)
        let repLen = repBuf.withUnsafeMutableBytes { ScreenWire.writeReport(report, into: $0) }
        XCTAssertEqual(Data(repBuf.prefix(repLen)), ScreenWire.encodeReport(report))
    }

    private func makeVideo(
        frame: UInt32,
        refFrame: UInt32,
        keyframe: Bool,
        frameBytes: UInt32,
        dataShards: UInt16,
        shard: UInt16,
        fill: UInt8,
        len: Int
    ) -> MediaVideoPacket {
        MediaVideoPacket(
            flags: keyframe ? MediaFlags.videoKeyframe : 0,
            frame: frame,
            refFrame: refFrame,
            frameBytes: frameBytes,
            dataShards: dataShards,
            parityShards: 1,
            shard: shard,
            sendTimeUs: 1000,
            captureAgeUs: 100,
            payload: Data(repeating: fill, count: len)
        )
    }
}
