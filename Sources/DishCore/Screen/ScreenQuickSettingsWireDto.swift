// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Exact Satellite Protocol 7/8 JSON payload for `POST /api/screen` and
/// `PATCH /api/screen/streams/{id}` (`D-103`, `ERR-WIRE-05/12`).
/// When `includeAutoResets` is `true` (live mid-stream updates / resets), emits
/// explicit Satellite reset sentinels (`0` / `"auto"`) for every resettable knob.
/// `StreamAudioPreset.mute` NEVER emits `audioChannels: 0`.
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
        audioChannels = resolved.audio == .mute
            ? nil
            : Self.resolvePositive(resolved.audio.channels, includeAutoResets: includeAutoResets)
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
