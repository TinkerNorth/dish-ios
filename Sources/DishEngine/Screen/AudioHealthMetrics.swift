// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Lock-free snapshot of audio output pipeline health for the 2 Hz `Audio stream`
/// sheet/drawer and diagnostics (zero locks, zero XPC calls).
package struct AudioHealthMetrics: Equatable, Sendable {
    package let isRunning: Bool
    package let isPlaying: Bool
    package let locallyMuted: Bool
    package let channels: Int
    package let hardwareOutputChannels: Int
    package let bufferedFrames: Int
    package let targetDepthFrames: Int
    package let underrunFrames: Int
    package let overrunFrames: Int
    package let hardwareBurstFrames: Int
    package let driftRate: Double
    package let outputDeviceName: String
    package let hardwareMaxOutputChannels: Int
    package let frameDurationMs: Double

    package static let idle = AudioHealthMetrics(
        isRunning: false,
        isPlaying: false,
        locallyMuted: false,
        channels: 2,
        hardwareOutputChannels: 2,
        bufferedFrames: 0,
        targetDepthFrames: AudioRingBuffer.defaultTargetDepthFrames,
        underrunFrames: 0,
        overrunFrames: 0,
        hardwareBurstFrames: 240,
        driftRate: 1.0
    )

    package init(
        isRunning: Bool,
        isPlaying: Bool,
        locallyMuted: Bool,
        channels: Int,
        hardwareOutputChannels: Int,
        bufferedFrames: Int,
        targetDepthFrames: Int,
        underrunFrames: Int,
        overrunFrames: Int,
        hardwareBurstFrames: Int,
        driftRate: Double,
        outputDeviceName: String = "",
        hardwareMaxOutputChannels: Int = 2,
        frameDurationMs: Double = 5.0
    ) {
        self.isRunning = isRunning
        self.isPlaying = isPlaying
        self.locallyMuted = locallyMuted
        self.channels = channels
        self.hardwareOutputChannels = hardwareOutputChannels
        self.bufferedFrames = bufferedFrames
        self.targetDepthFrames = targetDepthFrames
        self.underrunFrames = underrunFrames
        self.overrunFrames = overrunFrames
        self.hardwareBurstFrames = hardwareBurstFrames
        self.driftRate = driftRate
        self.outputDeviceName = outputDeviceName
        self.hardwareMaxOutputChannels = hardwareMaxOutputChannels
        self.frameDurationMs = frameDurationMs
    }

    package var queuedMs: Double {
        Double(bufferedFrames) / 48.0
    }

    package var targetMs: Double {
        Double(targetDepthFrames) / 48.0
    }

    package var hardwareBurstMs: Double {
        Double(hardwareBurstFrames) / 48.0
    }
}

package struct AudioPrevFrame8: Sendable {
    var c0: Float = 0
    var c1: Float = 0
    var c2: Float = 0
    var c3: Float = 0
    var c4: Float = 0
    var c5: Float = 0
    var c6: Float = 0
    var c7: Float = 0

    init() {}

    init(from src: UnsafePointer<Float>, channels: Int) {
        c0 = channels > 0 ? src[0] : 0
        c1 = channels > 1 ? src[1] : 0
        c2 = channels > 2 ? src[2] : 0
        c3 = channels > 3 ? src[3] : 0
        c4 = channels > 4 ? src[4] : 0
        c5 = channels > 5 ? src[5] : 0
        c6 = channels > 6 ? src[6] : 0
        c7 = channels > 7 ? src[7] : 0
    }

    func channel(_ index: Int) -> Float {
        switch index {
        case 0: c0
        case 1: c1
        case 2: c2
        case 3: c3
        case 4: c4
        case 5: c5
        case 6: c6
        default: c7
        }
    }
}
