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
        let bitrateChanged = target.bitrate != base.bitrate || target.bitrateMbps != base.bitrateMbps
        return SparseStreamSettings(
            resolution: changed(target.resolution, from: base.resolution),
            frameRate: changed(target.frameRate, from: base.frameRate),
            hdr: changed(target.hdr, from: base.hdr),
            bitrate: bitrateChanged ? target.bitrate : nil,
            bitrateMbps: changedOptional(target.bitrateMbps, from: base.bitrateMbps),
            pacingMode: changed(target.pacingMode, from: base.pacingMode),
            codec: changed(target.codec, from: base.codec),
            color: changed(target.color, from: base.color),
            audio: changed(target.audio, from: base.audio),
            soundStrategy: changed(target.soundStrategy, from: base.soundStrategy),
            displayStrategy: changed(target.displayStrategy, from: base.displayStrategy),
            sessionMode: changed(target.sessionMode, from: base.sessionMode),
            doubleRefresh: changed(target.doubleRefresh, from: base.doubleRefresh),
            preferredProtocol: changedOptional(target.preferredProtocol, from: base.preferredProtocol)
        )
    }

    private static func changed<T: Equatable>(_ value: T, from base: T) -> T? {
        value != base ? value : nil
    }

    private static func changedOptional<T: Equatable>(_ value: T?, from base: T?) -> T? {
        value != base ? value : nil
    }

    private static func dropLegacyDefault<T: Equatable>(_ value: T?, defaultValue: T, isLegacy: Bool) -> T? {
        if isLegacy, value == defaultValue {
            return nil
        }
        return value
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
        let isLegacy = legacyVirtual != nil
        self.init(
            resolution: Self.dropLegacyDefault(res, defaultValue: .auto, isLegacy: isLegacy),
            frameRate: Self.dropLegacyDefault(fps, defaultValue: .auto, isLegacy: isLegacy),
            hdr: Self.dropLegacyDefault(hdrVal, defaultValue: .auto, isLegacy: isLegacy),
            bitrate: Self.dropLegacyDefault(bit, defaultValue: .auto, isLegacy: isLegacy),
            bitrateMbps: bitMbps,
            pacingMode: Self.dropLegacyDefault(pacing, defaultValue: .balanced, isLegacy: isLegacy),
            codec: Self.dropLegacyDefault(cod, defaultValue: .auto, isLegacy: isLegacy),
            color: Self.dropLegacyDefault(col, defaultValue: .yuv420, isLegacy: isLegacy),
            audio: Self.dropLegacyDefault(aud, defaultValue: .auto, isLegacy: isLegacy),
            soundStrategy: Self.dropLegacyDefault(sndStrat, defaultValue: .auto, isLegacy: isLegacy),
            displayStrategy: Self.dropLegacyDefault(disp, defaultValue: .auto, isLegacy: isLegacy),
            sessionMode: Self.dropLegacyDefault(mode, defaultValue: .auto, isLegacy: isLegacy),
            doubleRefresh: Self.dropLegacyDefault(dbl, defaultValue: false, isLegacy: isLegacy),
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
        let path3 = isPath3Change(from: old, to: new)
        let path2 = isPath2Change(from: old, to: new)
        let path1 = isPath1Change(from: old, to: new)
        if !isSatellite {
            return (path3 || path2 || path1) ? .fastPath3 : .none
        }
        if path3 {
            return .fastPath3
        }
        if path2 {
            return .fastPath2
        }
        return path1 ? .fastPath1 : .none
    }

    private static func isPath3Change(from old: StreamQuickSettings, to new: StreamQuickSettings) -> Bool {
        old.codec != new.codec || old.color != new.color || old.audio != new.audio
    }

    private static func isPath2Change(from old: StreamQuickSettings, to new: StreamQuickSettings) -> Bool {
        old.resolution != new.resolution
            || old.frameRate != new.frameRate
            || old.hdr != new.hdr
            || old.displayStrategy != new.displayStrategy
            || old.sessionMode != new.sessionMode
            || old.doubleRefresh != new.doubleRefresh
    }

    private static func isPath1Change(from old: StreamQuickSettings, to new: StreamQuickSettings) -> Bool {
        old.effectiveBitrateKbps != new.effectiveBitrateKbps
            || old.pacingMode != new.pacingMode
            || old.soundStrategy != new.soundStrategy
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
        let dims = Self.resolveDimensions(
            resolved.resolution,
            displayWidth: displayWidth,
            displayHeight: displayHeight,
            includeAutoResets: includeAutoResets
        )
        maxWidth = dims.width
        maxHeight = dims.height
        maxFps = Self.resolvePositive(resolved.frameRate.fps, includeAutoResets: includeAutoResets)
        maxBitrateKbps = Self.resolvePositive(resolved.effectiveBitrateKbps, includeAutoResets: includeAutoResets)
        hdr = Self.wireHdr(resolved.hdr)
        codec = Self.wireCodec(resolved.codec, includeAutoResets: includeAutoResets)
        chroma = resolved.color.rawValue
        audioChannels = Self.resolvePositive(resolved.audio.channels, includeAutoResets: includeAutoResets)
        soundStrategy = resolved.soundStrategy.rawValue
        pacingMode = resolved.pacingMode.rawValue
        displayStrategy = resolved.displayStrategy.rawValue
    }

    private static func resolveDimensions(
        _ resolution: StreamResolutionPreset,
        displayWidth: Int,
        displayHeight: Int,
        includeAutoResets: Bool
    ) -> (width: Int?, height: Int?) {
        if let dim = resolution.dimensions {
            return (dim.width, dim.height)
        }
        if resolution == .native, displayWidth > 0, displayHeight > 0 {
            return (displayWidth, displayHeight)
        }
        return includeAutoResets ? (0, 0) : (nil, nil)
    }

    private static func resolvePositive(_ value: Int?, includeAutoResets: Bool) -> Int? {
        if let value, value > 0 {
            return value
        }
        return includeAutoResets ? 0 : nil
    }

    private static func wireHdr(_ hdr: StreamHdrPreset) -> String {
        switch hdr {
        case .auto: "auto"
        case .on: "hdr10"
        case .off: "sdr"
        }
    }

    private static func wireCodec(_ codec: StreamCodecPreset, includeAutoResets: Bool) -> String? {
        if codec == .auto || codec == .pyrowave {
            return includeAutoResets ? "auto" : nil
        }
        return codec.rawValue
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
