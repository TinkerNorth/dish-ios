// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Identifies one of the 11 D-103/D-105 stream setting knobs for per-field
/// `Default` vs `Custom` badges and one-action field resets.
package enum StreamSettingKnob: String, CaseIterable, Hashable, Sendable {
    case resolution
    case frameRate
    case hdr
    case bitrate
    case pacingMode
    case codec
    case color
    case audio
    case soundStrategy
    case displayStrategy
    case sessionMode
}

/// Sparse override layer for Tier 2 (Per-PC), Tier 3 (Per-Game `(pcId, appId)`),
/// and Tier 4 (transient live session) stream settings (`D-103`).
/// Every nil field inherits cleanly from the parent tier, and nil fields are
/// omitted from JSON so tvOS `UserDefaults` stays well under `< 100 KB`.
package struct SparseStreamSettings: Codable, Equatable, Sendable {
    package var resolution: StreamResolutionPreset?
    package var frameRate: StreamFrameRatePreset?
    package var hdr: StreamHdrPreset?
    package var bitrate: StreamBitratePreset?
    package var bitrateMbps: Int?
    package var pacingMode: StreamPacingMode?
    package var codec: StreamCodecPreset?
    package var color: StreamColorPreset?
    package var audio: StreamAudioPreset?
    package var soundStrategy: StreamSoundStrategyPreset?
    package var displayStrategy: StreamDisplayStrategyPreset?
    package var sessionMode: StreamSessionModePreset?
    package var doubleRefresh: Bool?
    package var preferredProtocol: HostProtocolKind?

    package static let empty = SparseStreamSettings()

    package init(
        resolution: StreamResolutionPreset? = nil,
        frameRate: StreamFrameRatePreset? = nil,
        hdr: StreamHdrPreset? = nil,
        bitrate: StreamBitratePreset? = nil,
        bitrateMbps: Int? = nil,
        pacingMode: StreamPacingMode? = nil,
        codec: StreamCodecPreset? = nil,
        color: StreamColorPreset? = nil,
        audio: StreamAudioPreset? = nil,
        soundStrategy: StreamSoundStrategyPreset? = nil,
        displayStrategy: StreamDisplayStrategyPreset? = nil,
        sessionMode: StreamSessionModePreset? = nil,
        doubleRefresh: Bool? = nil,
        preferredProtocol: HostProtocolKind? = nil
    ) {
        self.resolution = resolution
        self.frameRate = frameRate
        self.hdr = hdr
        self.bitrate = bitrate
        self.bitrateMbps = bitrateMbps
        self.pacingMode = pacingMode
        self.codec = codec
        self.color = color
        self.audio = audio
        self.soundStrategy = soundStrategy
        self.displayStrategy = displayStrategy
        self.sessionMode = sessionMode
        self.doubleRefresh = doubleRefresh
        self.preferredProtocol = preferredProtocol
    }

    package var isEmpty: Bool {
        self == .empty
    }

    package var hasCustomOverrides: Bool {
        !isEmpty
    }

    package var customKnobCount: Int {
        StreamSettingKnob.allCases.count(where: isCustomized)
    }

    package func isCustomized(_ knob: StreamSettingKnob) -> Bool {
        switch knob {
        case .resolution: resolution != nil
        case .frameRate: frameRate != nil
        case .hdr: hdr != nil
        case .bitrate: bitrate != nil || bitrateMbps != nil
        case .pacingMode: pacingMode != nil
        case .codec: codec != nil
        case .color: color != nil
        case .audio: audio != nil
        case .soundStrategy: soundStrategy != nil
        case .displayStrategy: displayStrategy != nil
        case .sessionMode: sessionMode != nil
        }
    }

    package mutating func resetKnob(_ knob: StreamSettingKnob) {
        switch knob {
        case .resolution: resolution = nil
        case .frameRate: frameRate = nil
        case .hdr: hdr = nil
        case .bitrate:
            bitrate = nil
            bitrateMbps = nil
        case .pacingMode: pacingMode = nil
        case .codec: codec = nil
        case .color: color = nil
        case .audio: audio = nil
        case .soundStrategy: soundStrategy = nil
        case .displayStrategy: displayStrategy = nil
        case .sessionMode: sessionMode = nil
        }
    }

    package func applying(onto base: StreamQuickSettings) -> StreamQuickSettings {
        var next = base
        applyVideoAndAudio(onto: &next)
        applyTransportAndMode(onto: &next)
        return next
    }

    private func applyVideoAndAudio(onto next: inout StreamQuickSettings) {
        if let resolution {
            next.resolution = resolution
        }
        if let frameRate {
            next.frameRate = frameRate
        }
        if let hdr {
            next.hdr = hdr
        }
        if let bitrate {
            next.bitrate = bitrate
            next.bitrateMbps = bitrateMbps
        } else if let bitrateMbps {
            next.bitrateMbps = bitrateMbps
        }
        if let pacingMode {
            next.pacingMode = pacingMode
        }
        if let codec {
            next.codec = codec
        }
    }

    private func applyTransportAndMode(onto next: inout StreamQuickSettings) {
        if let color {
            next.color = color
        }
        if let audio {
            next.audio = audio
        }
        if let soundStrategy {
            next.soundStrategy = soundStrategy
        }
        if let displayStrategy {
            next.displayStrategy = displayStrategy
        }
        if let sessionMode {
            next.sessionMode = sessionMode
        }
        if let doubleRefresh {
            next.doubleRefresh = doubleRefresh
        }
        if let preferredProtocol {
            next.preferredProtocol = preferredProtocol
        }
    }

    /// Merges non-nil fields from `overlay` on top of `self`.
    package func merging(_ overlay: SparseStreamSettings) -> SparseStreamSettings {
        SparseStreamSettings(
            resolution: overlay.resolution ?? resolution,
            frameRate: overlay.frameRate ?? frameRate,
            hdr: overlay.hdr ?? hdr,
            bitrate: overlay.bitrate ?? bitrate,
            bitrateMbps: (overlay.bitrate != nil || overlay.bitrateMbps != nil) ? overlay.bitrateMbps : bitrateMbps,
            pacingMode: overlay.pacingMode ?? pacingMode,
            codec: overlay.codec ?? codec,
            color: overlay.color ?? color,
            audio: overlay.audio ?? audio,
            soundStrategy: overlay.soundStrategy ?? soundStrategy,
            displayStrategy: overlay.displayStrategy ?? displayStrategy,
            sessionMode: overlay.sessionMode ?? sessionMode,
            doubleRefresh: overlay.doubleRefresh ?? doubleRefresh,
            preferredProtocol: overlay.preferredProtocol ?? preferredProtocol
        )
    }

    /// Computes minimal sparse overrides expressing the differences from `base` to `target`.
    package static func diff(from base: StreamQuickSettings, to target: StreamQuickSettings) -> SparseStreamSettings {
        SparseStreamSettings(
            resolution: target.resolution != base.resolution ? target.resolution : nil,
            frameRate: target.frameRate != base.frameRate ? target.frameRate : nil,
            hdr: target.hdr != base.hdr ? target.hdr : nil,
            bitrate: (target.bitrate != base.bitrate || target.bitrateMbps != base.bitrateMbps) ? target.bitrate : nil,
            bitrateMbps: target.bitrateMbps != base.bitrateMbps ? target.bitrateMbps : nil,
            pacingMode: target.pacingMode != base.pacingMode ? target.pacingMode : nil,
            codec: target.codec != base.codec ? target.codec : nil,
            color: target.color != base.color ? target.color : nil,
            audio: target.audio != base.audio ? target.audio : nil,
            soundStrategy: target.soundStrategy != base.soundStrategy ? target.soundStrategy : nil,
            displayStrategy: target.displayStrategy != base.displayStrategy ? target.displayStrategy : nil,
            sessionMode: target.sessionMode != base.sessionMode ? target.sessionMode : nil,
            doubleRefresh: target.doubleRefresh != base.doubleRefresh ? target.doubleRefresh : nil,
            preferredProtocol: target.preferredProtocol != base.preferredProtocol ? target.preferredProtocol : nil
        )
    }

    private enum CodingKeys: String, CodingKey {
        case resolution, frameRate, hdr, bitrate, bitrateMbps, pacingMode
        case codec, color, audio, soundStrategy, displayStrategy, sessionMode
        case virtualDisplay, doubleRefresh, preferredProtocol
    }

    /// Lenient decoder supporting both sparse JSON and legacy flat `StreamQuickSettings` records.
    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let res = try container.decodeIfPresent(StreamResolutionPreset.self, forKey: .resolution)
        let fps = try container.decodeIfPresent(StreamFrameRatePreset.self, forKey: .frameRate)
        let hdrVal = try container.decodeIfPresent(StreamHdrPreset.self, forKey: .hdr)
        let rawBit = try container.decodeIfPresent(String.self, forKey: .bitrate)
        let decodedBit = rawBit.flatMap(StreamBitratePreset.decodeLossless)
        let bit = decodedBit?.preset
        let bitMbps = try container.decodeIfPresent(Int.self, forKey: .bitrateMbps) ?? decodedBit?.legacyMbps
        let pacing = try container.decodeIfPresent(StreamPacingMode.self, forKey: .pacingMode)
        let cod = try container.decodeIfPresent(StreamCodecPreset.self, forKey: .codec)
        let col = try container.decodeIfPresent(StreamColorPreset.self, forKey: .color)
        let aud = try container.decodeIfPresent(StreamAudioPreset.self, forKey: .audio)
        let sndStrat = try container.decodeIfPresent(StreamSoundStrategyPreset.self, forKey: .soundStrategy)
        let legacyVirtual = try container.decodeIfPresent(Bool.self, forKey: .virtualDisplay)
        let disp = try container.decodeIfPresent(StreamDisplayStrategyPreset.self, forKey: .displayStrategy)
            ?? (legacyVirtual == true ? .virtual : nil)
        let mode = try container.decodeIfPresent(StreamSessionModePreset.self, forKey: .sessionMode)
        let dbl = try container.decodeIfPresent(Bool.self, forKey: .doubleRefresh)
        let proto = try container.decodeIfPresent(HostProtocolKind.self, forKey: .preferredProtocol)
        let isLegacyFullObject = legacyVirtual != nil
        self.init(
            resolution: (isLegacyFullObject && res == .auto) ? nil : res,
            frameRate: (isLegacyFullObject && fps == .auto) ? nil : fps,
            hdr: (isLegacyFullObject && hdrVal == .auto) ? nil : hdrVal,
            bitrate: (isLegacyFullObject && bit == .auto) ? nil : bit,
            bitrateMbps: bitMbps,
            pacingMode: (isLegacyFullObject && pacing == .balanced) ? nil : pacing,
            codec: (isLegacyFullObject && cod == .auto) ? nil : cod,
            color: (isLegacyFullObject && col == .yuv420) ? nil : col,
            audio: (isLegacyFullObject && aud == .auto) ? nil : aud,
            soundStrategy: (isLegacyFullObject && sndStrat == .auto) ? nil : sndStrat,
            displayStrategy: (isLegacyFullObject && disp == .auto) ? nil : disp,
            sessionMode: (isLegacyFullObject && mode == .auto) ? nil : mode,
            doubleRefresh: (isLegacyFullObject && dbl == false) ? nil : dbl,
            preferredProtocol: proto
        )
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(resolution, forKey: .resolution)
        try container.encodeIfPresent(frameRate, forKey: .frameRate)
        try container.encodeIfPresent(hdr, forKey: .hdr)
        try container.encodeIfPresent(bitrate, forKey: .bitrate)
        try container.encodeIfPresent(bitrateMbps, forKey: .bitrateMbps)
        try container.encodeIfPresent(pacingMode, forKey: .pacingMode)
        try container.encodeIfPresent(codec, forKey: .codec)
        try container.encodeIfPresent(color, forKey: .color)
        try container.encodeIfPresent(audio, forKey: .audio)
        try container.encodeIfPresent(soundStrategy, forKey: .soundStrategy)
        try container.encodeIfPresent(displayStrategy, forKey: .displayStrategy)
        try container.encodeIfPresent(sessionMode, forKey: .sessionMode)
        try container.encodeIfPresent(doubleRefresh, forKey: .doubleRefresh)
        try container.encodeIfPresent(preferredProtocol, forKey: .preferredProtocol)
    }
}

/// Deterministic 3-tier + live-session cascade resolver (`D-103`):
/// `Defaults -> Tier 1 Global -> Tier 2 Per-PC -> Tier 3 Per-Game -> Tier 4 Live Session`.
package enum StreamSettingsCascade {
    package static func resolve(
        global: StreamQuickSettings = .defaults,
        perPc: SparseStreamSettings = .empty,
        perGame: SparseStreamSettings = .empty,
        liveSession: SparseStreamSettings = .empty
    ) -> StreamQuickSettings {
        let afterPc = perPc.applying(onto: global)
        let afterGame = perGame.applying(onto: afterPc)
        return liveSession.applying(onto: afterGame)
    }
}

/// D-103 live mid-stream reconfiguration path classifier.
package enum StreamReconfigureFastPath: Equatable, Sendable {
    /// No effective wire settings changed.
    case none
    /// 0 ms lock-free atomic on Satellite (`bitrate`, `pacingMode`): zero status pill.
    case fastPath1
    /// < 150 ms seamless in-place on Satellite Protocol 7 (`resolution`, `frameRate`,
    /// `hdr`, `displayStrategy`, `sessionMode`): calm `Applying…` status pill.
    case fastPath2
    /// Codec/color/audio swap on Satellite, or any video/HDR/audio swap on Moonlight:
    /// calm `Switching…` status pill.
    case fastPath3

    package static func classify(
        from old: StreamQuickSettings,
        to new: StreamQuickSettings,
        isSatellite: Bool
    ) -> StreamReconfigureFastPath {
        guard old != new else { return .none }
        let path3Changed = old.codec != new.codec || old.color != new.color || old.audio != new.audio
        let path2Changed = old.resolution != new.resolution
            || old.frameRate != new.frameRate
            || old.hdr != new.hdr
            || old.displayStrategy != new.displayStrategy
            || old.sessionMode != new.sessionMode
            || old.doubleRefresh != new.doubleRefresh
        let path1Changed = old.effectiveBitrateKbps != new.effectiveBitrateKbps
            || old.pacingMode != new.pacingMode
            || old.soundStrategy != new.soundStrategy
        if !isSatellite {
            return (path3Changed || path2Changed || path1Changed) ? .fastPath3 : .none
        }
        if path3Changed {
            return .fastPath3
        }
        if path2Changed {
            return .fastPath2
        }
        return path1Changed ? .fastPath1 : .none
    }
}

/// Exact Satellite Protocol 7 JSON payload for `POST /api/screen { quickSettings }` (`D-103`).
/// When `includeAutoResets` is `true` (live mid-stream updates / resets), emits
/// explicit Satellite reset sentinels (`0` / `"auto"`) for every resettable knob
/// matching `satellite/src/core/screen/stream_params.cpp`. `sessionMode` is
/// carried strictly at top level on `ScreenWriteRequest` (never nested here).
package struct ScreenQuickSettingsWireDto: Encodable, Equatable, Sendable {
    package var maxWidth: Int?
    package var maxHeight: Int?
    package var maxFps: Int?
    package var maxBitrateKbps: Int?
    package var hdr: String?
    package var codec: String?
    package var chroma: String?
    package var audioChannels: Int?
    package var soundStrategy: String?
    package var pacingMode: String?
    package var displayStrategy: String?

    package init(
        resolved: StreamQuickSettings,
        displayWidth: Int,
        displayHeight: Int,
        includeAutoResets: Bool = false
    ) {
        if let dim = resolved.resolution.dimensions {
            maxWidth = dim.width
            maxHeight = dim.height
        } else if resolved.resolution == .native, displayWidth > 0, displayHeight > 0 {
            maxWidth = displayWidth
            maxHeight = displayHeight
        } else if includeAutoResets {
            maxWidth = 0
            maxHeight = 0
        }
        if let fps = resolved.frameRate.fps {
            maxFps = fps
        } else if includeAutoResets {
            maxFps = 0
        }
        if let kbps = resolved.effectiveBitrateKbps {
            maxBitrateKbps = kbps
        } else if includeAutoResets {
            maxBitrateKbps = 0
        }
        hdr = switch resolved.hdr {
        case .auto: "auto"
        case .on: "hdr10"
        case .off: "off"
        }
        if resolved.codec == .auto || resolved.codec == .pyrowave {
            codec = includeAutoResets ? "auto" : nil
        } else {
            codec = resolved.codec.rawValue
        }
        chroma = resolved.color.rawValue
        if let channels = resolved.audio.channels, channels > 0 {
            audioChannels = channels
        } else if includeAutoResets {
            audioChannels = 0
        }
        soundStrategy = resolved.soundStrategy.rawValue
        pacingMode = resolved.pacingMode.rawValue
        displayStrategy = resolved.displayStrategy.rawValue
    }

    private enum CodingKeys: String, CodingKey {
        case maxWidth, maxHeight, maxFps, maxBitrateKbps
        case hdr, codec, chroma, audioChannels, soundStrategy
        case pacingMode, displayStrategy
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(maxWidth, forKey: .maxWidth)
        try container.encodeIfPresent(maxHeight, forKey: .maxHeight)
        try container.encodeIfPresent(maxFps, forKey: .maxFps)
        try container.encodeIfPresent(maxBitrateKbps, forKey: .maxBitrateKbps)
        try container.encodeIfPresent(hdr, forKey: .hdr)
        try container.encodeIfPresent(codec, forKey: .codec)
        try container.encodeIfPresent(chroma, forKey: .chroma)
        try container.encodeIfPresent(audioChannels, forKey: .audioChannels)
        try container.encodeIfPresent(soundStrategy, forKey: .soundStrategy)
        try container.encodeIfPresent(pacingMode, forKey: .pacingMode)
        try container.encodeIfPresent(displayStrategy, forKey: .displayStrategy)
    }
}

/// D-104 offline artwork variant requested from `GET /api/screen/apps/{id}/art?kind=`.
package enum AppArtKind: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case cover
    case hero
    case logo
    case icon
}

/// D-104 library sort modes. Default is `.recommended`
/// (`Running -> Recently played -> Most played -> Name (A to Z)`).
package enum LibrarySortOrder: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case recommended
    case recentlyPlayed
    case mostPlayed
    case nameAscending
}

/// D-104 library filter chips.
package enum LibraryFilterKind: Hashable, Sendable {
    case all
    case installed
    case running
    case customSettings
    case source(String)
}
