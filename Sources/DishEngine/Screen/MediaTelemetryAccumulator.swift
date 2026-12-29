// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Inline, thread-confined, zero-allocation value struct holding all per-stage
/// timing, bitrate, packet-loss, jitter, FPS, and picture-status accumulators
/// for `MediaReceiveRunner` on `ThreadRole.mediaReceive` (zero locks, zero heap
/// allocations under both `-Onone` and `-O`).
@frozen
package struct MediaTelemetryAccumulator {
    package var lastPipelineUs: UInt16 = 0
    package var hasCaptureToDisplayUs = false
    package var lastCaptureToDisplayUs: UInt64 = 0
    package var lastCaptureUs = 0
    package var lastEncodeUs = 0
    package var lastHostQueueUs = 0
    package var lastClientDecodeUs = 0
    package var lastJitterUs = 0
    package var hasPrevRttUs = false
    package var prevRttUs: UInt64 = 0
    package var framesDropped = 0
    package var lastFrameHdr10 = false
    package var rateWindowStartUs: UInt64 = 0
    package var rateWindowBytes: UInt64 = 0
    package var rateWindowReceivedStart: UInt64 = 0
    package var rateWindowHighestStart: UInt64 = 0
    package var rateWindowHasBaseline = false
    package var measuredBitrateBps = 0
    package var hasMeasuredLoss = false
    package var measuredLossPerMillion = 0
    package var currentWidth = 0
    package var currentHeight = 0
    package var hasPicture = false
    package var stalled = false
    package var videoBlocked = false
    package var fpsWindowStartUs: UInt64 = 0
    package var fpsFrameCount = 0
    package var measuredFps = 0

    package init(streamHdr10: Bool = false) {
        lastFrameHdr10 = streamHdr10
    }

    package mutating func seedWindows(nowUs: UInt64) {
        fpsWindowStartUs = nowUs
        rateWindowStartUs = nowUs
    }

    package mutating func resetVideo() {
        hasPicture = false
        currentWidth = 0
        currentHeight = 0
        videoBlocked = false
    }

    package mutating func noteRenderedFrame(nowUs: UInt64) {
        fpsFrameCount &+= 1
        if nowUs >= fpsWindowStartUs &+ 1_000_000 {
            let elapsedUs = nowUs &- fpsWindowStartUs
            let denom: UInt64 = elapsedUs >= 1000 ? elapsedUs : 1000
            let scaled = (UInt64(fpsFrameCount) &* 1_000_000 &+ (denom >> 1)) / denom
            measuredFps = Int(min(scaled, UInt64(Int.max)))
            fpsFrameCount = 0
            fpsWindowStartUs = nowUs
        }
    }

    /// Accumulates received bytes & packet-number span; returns `true` when the
    /// 1-second rate window rolled over and refreshed `measuredBitrateBps` / loss.
    @discardableResult
    package mutating func noteReceivedDatagram(
        bytes: Int,
        packetNumber: UInt64,
        receivedPackets: UInt64,
        nowUs: UInt64
    ) -> Bool {
        let clampedBytes: UInt64 = bytes > 0 ? UInt64(bytes) : 0
        if !rateWindowHasBaseline {
            rateWindowHasBaseline = true
            rateWindowStartUs = nowUs
            rateWindowBytes = clampedBytes
            rateWindowReceivedStart = receivedPackets
            rateWindowHighestStart = packetNumber
            return false
        }
        rateWindowBytes &+= clampedBytes
        let elapsed = nowUs > rateWindowStartUs ? (nowUs &- rateWindowStartUs) : 0
        guard elapsed >= 1_000_000 else { return false }
        let bits = rateWindowBytes &* 8
        measuredBitrateBps = Int(min((bits &* 1_000_000) / elapsed, UInt64(Int.max)))
        let expected = packetNumber > rateWindowHighestStart ? (packetNumber &- rateWindowHighestStart) : 0
        let received = receivedPackets >= rateWindowReceivedStart ? (receivedPackets &- rateWindowReceivedStart) : 0
        if expected > 0 {
            let lost = expected > received ? (expected &- received) : 0
            let ppm = min((lost &* 1_000_000) / expected, 1_000_000)
            hasMeasuredLoss = true
            measuredLossPerMillion = Int(ppm)
        }
        rateWindowStartUs = nowUs
        rateWindowBytes = 0
        rateWindowReceivedStart = receivedPackets
        rateWindowHighestStart = packetNumber
        return true
    }

    package mutating func notePongRtt(_ rttUs: UInt64) {
        if hasPrevRttUs {
            let delta = rttUs >= prevRttUs ? (rttUs &- prevRttUs) : (prevRttUs &- rttUs)
            let deltaInt = Int(min(delta, UInt64(Int.max)))
            lastJitterUs &+= (deltaInt &- lastJitterUs) / 16
        }
        hasPrevRttUs = true
        prevRttUs = rttUs
    }

    package mutating func noteHostFrameTimings(
        captureUs: UInt32,
        encodeUs: UInt32,
        captureAgeUs: UInt32,
        isHdr10: Bool,
        streamHdr10: Bool
    ) {
        if captureUs > 0 {
            lastCaptureUs = Int(captureUs)
        }
        if encodeUs > 0 {
            lastEncodeUs = Int(encodeUs)
        }
        let hostWork = lastCaptureUs &+ lastEncodeUs
        if captureAgeUs > 0 {
            let age = Int(captureAgeUs)
            lastHostQueueUs = age > hostWork ? (age &- hostWork) : 0
        }
        lastFrameHdr10 = isHdr10 || streamHdr10
    }

    package mutating func noteDecodedFrame(
        decodeUs: UInt64,
        captureUs: UInt32,
        encodeUs: UInt32,
        captureAgeUs: UInt32,
        isHdr10: Bool,
        streamHdr10: Bool,
        arrivalUs: UInt64,
        captureToDisplayUs: UInt64?,
        width: Int,
        height: Int,
        nowUs: UInt64
    ) -> Bool {
        if decodeUs > 0 {
            lastClientDecodeUs = Int(min(decodeUs, UInt64(Int.max)))
        }
        let hdrChanged = isHdr10 != lastFrameHdr10
        if captureUs > 0 || encodeUs > 0 || hdrChanged {
            noteHostFrameTimings(
                captureUs: captureUs,
                encodeUs: encodeUs,
                captureAgeUs: captureAgeUs,
                isHdr10: isHdr10,
                streamHdr10: streamHdr10
            )
        }
        if nowUs >= arrivalUs {
            lastPipelineUs = saturateU16(nowUs &- arrivalUs)
        }
        if let e2e = captureToDisplayUs {
            hasCaptureToDisplayUs = true
            lastCaptureToDisplayUs = e2e
        }
        var statsChanged = false
        if width > 0, height > 0,
           width != currentWidth || height != currentHeight || !hasPicture || hdrChanged
        {
            currentWidth = width
            currentHeight = height
            hasPicture = true
            statsChanged = true
        }
        noteRenderedFrame(nowUs: nowUs)
        return statsChanged
    }

    package func hotValues(bestRttUs: UInt64?) -> ScreenTelemetryHotValues {
        let rttUs = Int(min(bestRttUs ?? 0, UInt64(Int.max)))
        return ScreenTelemetryHotValues(
            captureUs: lastCaptureUs,
            encodeUs: lastEncodeUs,
            hostQueueUs: lastHostQueueUs,
            networkRttUs: rttUs,
            networkOneWayUs: rttUs / 2,
            jitterUs: lastJitterUs,
            clientDecodeUs: lastClientDecodeUs,
            clientPipelineUs: Int(lastPipelineUs),
            fps: measuredFps,
            bitrateBps: measuredBitrateBps,
            lossPerMillion: hasMeasuredLoss ? measuredLossPerMillion : nil,
            framesDropped: framesDropped,
            hdr10Active: lastFrameHdr10
        )
    }

    package func makeStats(
        bestRttUs: UInt64?,
        codec: ScreenVideoCodec?,
        captureStrategy: String?
    ) -> ScreenStreamStats {
        let latencyMs: Int? = if hasCaptureToDisplayUs {
            Int((lastCaptureToDisplayUs &+ 500) / 1000)
        } else if let rtt = bestRttUs {
            Int((rtt / 2 &+ UInt64(lastPipelineUs) &+ 500) / 1000)
        } else {
            nil
        }
        let rttMs = bestRttUs.map { Int(($0 &+ 500) / 1000) }
        let decodeMs: Int? = lastClientDecodeUs > 0 ? (lastClientDecodeUs &+ 500) / 1000 : nil
        let codecName: String? = switch codec {
        case .av1: "AV1"
        case .hevc: "HEVC"
        case .h264: "H.264"
        case nil: nil
        }
        let strategyName: String? = switch captureStrategy?.lowercased() {
        case "virtual", "virtual_driver_encode", "virtual_capture": "Virtual"
        case "mirror", "physical_mirror": "Mirror"
        default: nil
        }
        let lossPercent = hasMeasuredLoss ? min(max(Double(measuredLossPerMillion) / 10000.0, 0.0), 100.0) : 0.0
        return ScreenStreamStats(
            width: currentWidth,
            height: currentHeight,
            fps: measuredFps,
            latencyMs: latencyMs,
            rttMs: rttMs,
            decodeMs: decodeMs,
            bitsPerSecond: UInt64(max(0, measuredBitrateBps)),
            lossPercent: lossPercent,
            codec: codecName,
            captureStrategy: strategyName,
            stalled: stalled,
            videoBlocked: videoBlocked,
            hasPicture: hasPicture,
            hdr10: lastFrameHdr10
        )
    }
}

/// Inline, thread-confined value struct holding active media-stream flags,
/// uplink sequence counters, and timer stamps for `MediaReceiveRunner`
/// (zero locks, zero heap allocations under both `-Onone` and `-O`).
@frozen
package struct MediaWireState {
    package static let defaultFrameIntervalUs: UInt64 = 16667

    package var videoEnabled: Bool
    package var audioEnabled: Bool
    package var audioChannels: Int
    package var codec: ScreenVideoCodec?
    package var videoFps: Int
    package var streamHdr10: Bool
    package var streamChroma444: Bool
    package var maxFrameBytes: Int

    package var nextUpPacketNumber: UInt64 = 0
    package var nextPingSeq: UInt32 = 1
    package var framesSinceReport = 0
    package var lastGapReportedFrame: UInt32 = 0

    package var firstPacketSeen = false
    package var lastActivityUs: UInt64 = 0
    package var lastPingUs: UInt64 = 0
    package var lastReportUs: UInt64 = 0
    package var lastPollTriggeredUs: UInt64 = 0
    package var lastStatsPublishUs: UInt64 = 0
    package var streamEnded = false

    package var frameIntervalUs: UInt64 {
        videoFps > 0 ? UInt64(1_000_000 / max(videoFps, 1)) : Self.defaultFrameIntervalUs
    }

    package init(
        videoEnabled: Bool,
        audioEnabled: Bool,
        audioChannels: Int,
        codec: ScreenVideoCodec?,
        videoFps: Int,
        streamHdr10: Bool,
        streamChroma444: Bool,
        maxFrameBytes: Int
    ) {
        self.videoEnabled = videoEnabled
        self.audioEnabled = audioEnabled
        self.audioChannels = audioChannels
        self.codec = codec
        self.videoFps = videoFps
        self.streamHdr10 = streamHdr10
        self.streamChroma444 = streamChroma444
        self.maxFrameBytes = maxFrameBytes
    }

    package mutating func seedTimers(nowUs: UInt64) {
        lastActivityUs = nowUs
        lastStatsPublishUs = nowUs
    }

    package mutating func resetVideoReporting() {
        framesSinceReport = 0
        lastGapReportedFrame = 0
    }
}
