// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Actionable single-fix streaming diagnostic (`D-102`).
/// Surfaces ONLY when a concrete, self-service fix can immediately resolve an
/// active stream issue (never vague telemetry noise).
package enum StreamDiagnosticFix: Equatable, Sendable {
    /// Zero UDP media packets arrived for >= 3 s after stream opened.
    case udpPortBlocked(port: Int)
    /// Host monitor is powered off or headless (`videoBlocked == true`).
    case headlessDisplayOff
    /// Sustained packet loss > 5% for >= 5 s: offer one-tap bitrate reduction.
    case sustainedPacketLoss(lossPercent: Double)
    /// Hardware HEVC/AV1 decoder repeatedly failed: offer one-tap H.264 fallback.
    case decoderFallbackToH264(failedCodec: String)
}

/// Pure, deterministic classifier for `StreamDiagnosticFix` (`D-102`).
package struct StreamDiagnosticInputs: Equatable, Sendable {
    package let streamStartedSecondsAgo: Double
    package let packetsReceived: UInt64
    package let mediaPort: Int
    package let videoBlocked: Bool
    package let lossPercent: Double
    package let highLossDurationSeconds: Double
    package let consecutiveDecodeFailures: Int
    package let activeCodec: String

    package init(
        streamStartedSecondsAgo: Double = 0,
        packetsReceived: UInt64 = 0,
        mediaPort: Int = ProtocolConstants.defaultScreenPort,
        videoBlocked: Bool = false,
        lossPercent: Double = 0,
        highLossDurationSeconds: Double = 0,
        consecutiveDecodeFailures: Int = 0,
        activeCodec: String = "HEVC"
    ) {
        self.streamStartedSecondsAgo = streamStartedSecondsAgo
        self.packetsReceived = packetsReceived
        self.mediaPort = mediaPort
        self.videoBlocked = videoBlocked
        self.lossPercent = lossPercent
        self.highLossDurationSeconds = highLossDurationSeconds
        self.consecutiveDecodeFailures = consecutiveDecodeFailures
        self.activeCodec = activeCodec
    }
}

package enum StreamDiagnosticClassifier {
    package static let udpBlockGraceSeconds = 3.0
    package static let sustainedLossThresholdPercent = 5.0
    package static let sustainedLossDurationSeconds = 5.0
    package static let decodeFailureThreshold = 3

    package static func classify(_ input: StreamDiagnosticInputs) -> StreamDiagnosticFix? {
        if input.streamStartedSecondsAgo >= udpBlockGraceSeconds, input.packetsReceived == 0 {
            return .udpPortBlocked(port: input.mediaPort)
        }
        if input.videoBlocked {
            return .headlessDisplayOff
        }
        if input.consecutiveDecodeFailures >= decodeFailureThreshold,
           input.activeCodec.lowercased() != "h264",
           input.activeCodec.lowercased() != "h.264"
        {
            return .decoderFallbackToH264(failedCodec: input.activeCodec)
        }
        if input.lossPercent > sustainedLossThresholdPercent,
           input.highLossDurationSeconds >= sustainedLossDurationSeconds
        {
            return .sustainedPacketLoss(lossPercent: input.lossPercent)
        }
        return nil
    }
}
