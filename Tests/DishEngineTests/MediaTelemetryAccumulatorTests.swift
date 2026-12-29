// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Sub-millisecond unit tests for inline `@frozen` hot-path value structs
/// `MediaTelemetryAccumulator` and `MediaWireState`.
final class MediaTelemetryAccumulatorTests: XCTestCase {

    func testFpsAndBitrateLossWindowAccumulation() {
        var acc = MediaTelemetryAccumulator(streamHdr10: false)
        acc.seedWindows(nowUs: 1_000_000)

        for idx in 1 ... 60 {
            acc.noteRenderedFrame(nowUs: 1_000_000 + UInt64(idx) * 16667)
        }
        XCTAssertEqual(acc.measuredFps, 60)

        // Baseline datagram at t=1.0 s, packet #100, received=10
        XCTAssertFalse(acc.noteReceivedDatagram(bytes: 1000, packetNumber: 100, receivedPackets: 10, nowUs: 1_000_000))
        // Mid-window datagrams
        XCTAssertFalse(acc.noteReceivedDatagram(bytes: 50000, packetNumber: 150, receivedPackets: 55, nowUs: 1_500_000))
        // Rollover at t=2.0 s: expected=100 packets (200-100), received=90 (100-10) -> 10% loss (100_000 ppm)
        let rolled = acc.noteReceivedDatagram(bytes: 74000, packetNumber: 200, receivedPackets: 100, nowUs: 2_000_000)
        XCTAssertTrue(rolled)
        XCTAssertEqual(acc.measuredBitrateBps, 125_000 * 8)
        XCTAssertTrue(acc.hasMeasuredLoss)
        XCTAssertEqual(acc.measuredLossPerMillion, 100_000)

        let stats = acc.makeStats(bestRttUs: 4000, codec: .hevc, captureStrategy: "virtual_driver_encode")
        XCTAssertEqual(stats.lossPercent, 10.0, accuracy: 0.01)
        XCTAssertEqual(stats.codec, "HEVC")
        XCTAssertEqual(stats.captureStrategy, "Virtual")
        XCTAssertEqual(stats.rttMs, 4)
    }

    func testRttJitterAndHostFrameTimingClamping() {
        var acc = MediaTelemetryAccumulator(streamHdr10: false)
        acc.notePongRtt(10000)
        XCTAssertEqual(acc.lastJitterUs, 0)
        acc.notePongRtt(26000)
        XCTAssertEqual(acc.lastJitterUs, 1000, "RFC 3550 1/16 EWMA on 16000 us delta")

        acc.noteHostFrameTimings(captureUs: 1500, encodeUs: 2500, captureAgeUs: 5200, isHdr10: true, streamHdr10: false)
        XCTAssertEqual(acc.lastCaptureUs, 1500)
        XCTAssertEqual(acc.lastEncodeUs, 2500)
        XCTAssertEqual(acc.lastHostQueueUs, 1200)
        XCTAssertTrue(acc.lastFrameHdr10)

        let hot = acc.hotValues(bestRttUs: 10000)
        XCTAssertEqual(hot.networkRttUs, 10000)
        XCTAssertEqual(hot.networkOneWayUs, 5000)
        XCTAssertEqual(hot.jitterUs, 1000)
        XCTAssertTrue(hot.hdr10Active)
    }

    func testDecodedFrameStatsUpdateAndReset() {
        var acc = MediaTelemetryAccumulator(streamHdr10: false)
        acc.seedWindows(nowUs: 0)
        let event = DecodedVideoEvent(
            frame: 1,
            isKeyframe: true,
            captureUs: 1000,
            encodeUs: 2000,
            captureAgeUs: 3500,
            arrivalUs: 100_000,
            decodeUs: 2200,
            width: 2560,
            height: 1440,
            failed: false
        )
        let changed = acc.noteDecodedFrame(event, streamHdr10: false, captureToDisplayUs: 12000, nowUs: 104_000)
        XCTAssertTrue(changed)
        XCTAssertTrue(acc.hasPicture)
        XCTAssertEqual(acc.currentWidth, 2560)
        XCTAssertEqual(acc.currentHeight, 1440)
        XCTAssertEqual(acc.lastPipelineUs, 4000)
        XCTAssertEqual(acc.makeStats(bestRttUs: 2000, codec: .av1, captureStrategy: nil).latencyMs, 12)

        acc.resetVideo()
        XCTAssertFalse(acc.hasPicture)
        XCTAssertEqual(acc.currentWidth, 0)
    }

    func testWireStateFrameIntervalAndReportingReset() {
        var wire = MediaWireState(
            videoEnabled: true,
            audioEnabled: true,
            audioChannels: 6,
            codec: .hevc,
            videoFps: 120,
            streamHdr10: true,
            streamChroma444: false,
            maxFrameBytes: 512_000
        )
        XCTAssertEqual(wire.frameIntervalUs, 8333)
        wire.framesSinceReport = 5
        wire.lastGapReportedFrame = 99
        wire.resetVideoReporting()
        XCTAssertEqual(wire.framesSinceReport, 0)
        XCTAssertEqual(wire.lastGapReportedFrame, 0)
    }
}
