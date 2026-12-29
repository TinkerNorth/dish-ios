// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure D-110 Video vs Audio stream settings domain separation (`arch/03` Phase 0,
// `DRIFT-001`, `DRIFT-002`, `DRIFT-006`). Splits the 9 Video/Session knobs from
// the 2 Audio knobs at the type level so Video stream and Audio stream sheets,
// Save, and Reset never cross-contaminate.

import Foundation

/// Strictly the 9 Video & Session knobs exposed in the live `Video stream` UI (`D-110`).
package struct VideoStreamSettings: Codable, Equatable, Hashable, Sendable {
    package var resolution: StreamResolutionPreset
    package var frameRate: StreamFrameRatePreset
    package var hdr: StreamHdrPreset
    package var bitrate: StreamBitratePreset
    package var bitrateMbps: Int?
    package var pacingMode: StreamPacingMode
    package var codec: StreamCodecPreset
    package var color: StreamColorPreset
    package var displayStrategy: StreamDisplayStrategyPreset
    package var sessionMode: StreamSessionModePreset
    package var doubleRefresh: Bool

    package init(
        resolution: StreamResolutionPreset = .auto,
        frameRate: StreamFrameRatePreset = .auto,
        hdr: StreamHdrPreset = .auto,
        bitrate: StreamBitratePreset = .auto,
        bitrateMbps: Int? = nil,
        pacingMode: StreamPacingMode = .balanced,
        codec: StreamCodecPreset = .auto,
        color: StreamColorPreset = .yuv420,
        displayStrategy: StreamDisplayStrategyPreset = .auto,
        sessionMode: StreamSessionModePreset = .auto,
        doubleRefresh: Bool = false
    ) {
        self.resolution = resolution
        self.frameRate = frameRate
        self.hdr = hdr
        self.bitrate = bitrate
        self.bitrateMbps = bitrateMbps.map {
            min(max($0, StreamBitratePreset.minManualMbps), StreamBitratePreset.maxManualMbps)
        }
        self.pacingMode = pacingMode
        self.codec = codec
        self.color = color
        self.displayStrategy = displayStrategy
        self.sessionMode = sessionMode
        self.doubleRefresh = doubleRefresh
    }
}

/// Strictly the 2 Audio knobs exposed in the `Audio stream` UI (`D-110`).
package struct AudioStreamSettings: Codable, Equatable, Hashable, Sendable {
    package var soundFormat: StreamAudioPreset
    package var soundStrategy: StreamSoundStrategyPreset

    package init(
        soundFormat: StreamAudioPreset = .auto,
        soundStrategy: StreamSoundStrategyPreset = .auto
    ) {
        self.soundFormat = soundFormat == .mute ? .auto : soundFormat
        self.soundStrategy = soundStrategy
    }
}

package extension StreamQuickSettings {
    /// Extracts or writes strictly the 9 Video/Session knobs without touching Audio.
    var videoSettings: VideoStreamSettings {
        get {
            VideoStreamSettings(
                resolution: resolution,
                frameRate: frameRate,
                hdr: hdr,
                bitrate: bitrate,
                bitrateMbps: bitrateMbps,
                pacingMode: pacingMode,
                codec: codec,
                color: color,
                displayStrategy: displayStrategy,
                sessionMode: sessionMode,
                doubleRefresh: doubleRefresh
            )
        }
        set {
            resolution = newValue.resolution
            frameRate = newValue.frameRate
            hdr = newValue.hdr
            bitrate = newValue.bitrate
            bitrateMbps = newValue.bitrateMbps
            pacingMode = newValue.pacingMode
            codec = newValue.codec
            color = newValue.color
            displayStrategy = newValue.displayStrategy
            sessionMode = newValue.sessionMode
            doubleRefresh = newValue.doubleRefresh
        }
    }

    /// Extracts or writes strictly the 2 Audio knobs without touching Video.
    var audioSettings: AudioStreamSettings {
        get {
            AudioStreamSettings(soundFormat: audio, soundStrategy: soundStrategy)
        }
        set {
            audio = newValue.soundFormat == .mute ? .auto : newValue.soundFormat
            soundStrategy = newValue.soundStrategy
        }
    }
}

package extension SparseStreamSettings {
    /// Returns a sparse override containing ONLY Video/Session fields (Audio fields cleared).
    func videoOnly() -> SparseStreamSettings {
        SparseStreamSettings(
            resolution: resolution,
            frameRate: frameRate,
            hdr: hdr,
            bitrate: bitrate,
            bitrateMbps: bitrateMbps,
            pacingMode: pacingMode,
            codec: codec,
            color: color,
            audio: nil,
            soundStrategy: nil,
            displayStrategy: displayStrategy,
            sessionMode: sessionMode,
            doubleRefresh: doubleRefresh,
            preferredProtocol: preferredProtocol
        )
    }

    /// Returns a sparse override containing ONLY Audio fields (Video/Session fields cleared).
    func audioOnly() -> SparseStreamSettings {
        SparseStreamSettings(
            audio: audio,
            soundStrategy: soundStrategy
        )
    }

    /// Returns a copy with all Video/Session overrides reset while preserving Audio overrides.
    func clearingVideo() -> SparseStreamSettings {
        SparseStreamSettings(
            audio: audio,
            soundStrategy: soundStrategy,
            preferredProtocol: preferredProtocol
        )
    }

    /// Returns a copy with all Audio overrides reset while preserving Video/Session overrides.
    func clearingAudio() -> SparseStreamSettings {
        videoOnly()
    }

    /// True when any Video/Session override field is customized.
    var hasVideoOverrides: Bool {
        resolution != nil
            || frameRate != nil
            || hdr != nil
            || bitrate != nil
            || bitrateMbps != nil
            || pacingMode != nil
            || codec != nil
            || color != nil
            || displayStrategy != nil
            || sessionMode != nil
            || doubleRefresh != nil
    }

    /// True when either Audio override field (`audio` or `soundStrategy`) is customized.
    var hasAudioOverrides: Bool {
        audio != nil || soundStrategy != nil
    }
}
