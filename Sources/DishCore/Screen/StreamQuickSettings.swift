// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Live Telemetry HUD display density (`D-101`): Off, 2-line Compact, or Full 14-field HUD.
package enum TelemetryHudMode: String, Codable, Equatable, Sendable, CaseIterable {
    case off
    case compact
    case full

    package var isVisible: Bool {
        self != .off
    }

    package var next: TelemetryHudMode {
        switch self {
        case .off: .compact
        case .compact: .full
        case .full: .off
        }
    }
}

/// Resolution target for Stream Settings (`D-103`).
/// `auto` matches the active display natively; `native` forces 1:1 physical pixels.
package enum StreamResolutionPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case p720
    case p1080
    case p1440
    case p4k
    case native

    package var dimensions: (width: Int, height: Int)? {
        switch self {
        case .auto, .native: nil
        case .p720: (1280, 720)
        case .p1080: (1920, 1080)
        case .p1440: (2560, 1440)
        case .p4k: (3840, 2160)
        }
    }
}

/// Refresh-rate target for Stream Settings (`D-103`), up to `240 Hz` and above.
package enum StreamFrameRatePreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case fps30
    case fps60
    case fps90
    case fps120
    case fps144
    case fps165
    case fps240

    package var fps: Int? {
        switch self {
        case .auto: nil
        case .fps30: 30
        case .fps60: 60
        case .fps90: 90
        case .fps120: 120
        case .fps144: 144
        case .fps165: 165
        case .fps240: 240
        }
    }
}

/// Canonical 11-stop fleet bitrate ladder (`D-105`):
/// `Auto, 5, 10, 20, 35, 50, 80, 100, 150, 200, 250 Mbps`.
/// Legacy saved raw values (`"mbps120"`, `"mbps160"`, `"mbps180"`) decode
/// losslessly while preserving the exact saved Mbps value until changed.
package enum StreamBitratePreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case mbps5
    case mbps10
    case mbps20
    case mbps35
    case mbps50
    case mbps80
    case mbps100
    case mbps150
    case mbps200
    case mbps250

    package static let minManualMbps = 5
    package static let maxManualMbps = 250

    package var mbps: Int? {
        switch self {
        case .auto: nil
        case .mbps5: 5
        case .mbps10: 10
        case .mbps20: 20
        case .mbps35: 35
        case .mbps50: 50
        case .mbps80: 80
        case .mbps100: 100
        case .mbps150: 150
        case .mbps200: 200
        case .mbps250: 250
        }
    }

    package var kbps: Int? {
        mbps.map { $0 * 1000 }
    }

    /// True when `explicitMbps` is a lossless legacy saved value outside the 11 canonical stops.
    package static func isSavedLegacyMbps(_ mbps: Int?) -> Bool {
        guard let mbps else { return false }
        return !allCases.contains { $0.mbps == mbps }
    }

    /// Maps raw JSON string (including retired legacy bitrate stops) to a
    /// canonical stop plus any preserved legacy Mbps cap (`DRIFT-008`).
    package static func decodeLossless(_ raw: String) -> (preset: StreamBitratePreset, legacyMbps: Int?)? {
        if let exact = StreamBitratePreset(rawValue: raw) {
            return (exact, nil)
        }
        switch raw {
        case "mbps15": return (.mbps10, 15)
        case "mbps25": return (.mbps20, 25)
        case "mbps30": return (.mbps35, 30)
        case "mbps40": return (.mbps35, 40)
        case "mbps65": return (.mbps50, 65)
        case "mbps120": return (.mbps100, 120)
        case "mbps160": return (.mbps150, 160)
        case "mbps180": return (.mbps150, 180)
        default: return nil
        }
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let decoded = Self.decodeLossless(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown StreamBitratePreset rawValue '\(raw)'"
            )
        }
        self = decoded.preset
    }

    /// Steps one tier down for the actionable ">5% loss -> Lower bitrate" quick fix.
    package var steppedDown: StreamBitratePreset {
        switch self {
        case .mbps250: .mbps200
        case .mbps200: .mbps150
        case .mbps150: .mbps100
        case .mbps100: .mbps80
        case .mbps80: .mbps50
        case .mbps50: .mbps35
        case .mbps35: .mbps20
        case .mbps20: .mbps10
        case .mbps10, .mbps5: .mbps5
        case .auto: .mbps20
        }
    }
}

/// Pure estimator for Satellite Auto adaptive bitrate range (`2..150 Mbps`).
package struct SatelliteAutoBitrateRange: Equatable, Sendable {
    package let floorMbps: Int
    package let startMbps: Int
    package let ceilingMbps: Int

    package static func estimate(width: Int, height: Int, fps: Int, hdr10: Bool) -> SatelliteAutoBitrateRange {
        let pixels = max(width, 640) * max(height, 480)
        let baseStart: Int = if pixels >= 3840 * 2160 {
            fps >= 100 ? 90 : 55
        } else if pixels >= 2560 * 1440 {
            fps >= 100 ? 50 : 35
        } else {
            fps >= 100 ? 30 : 20
        }
        let start = hdr10 ? min(baseStart + 10, 150) : baseStart
        return SatelliteAutoBitrateRange(floorMbps: 2, startMbps: start, ceilingMbps: 150)
    }
}

/// Frame pacing preference (`D-103` Fast Path 1 lock-free atomic).
package enum StreamPacingMode: String, Codable, Equatable, Sendable, CaseIterable {
    case lowestLatency = "lowest_latency"
    case balanced
    case smooth
}

/// Video codec override (`D-103`: `Auto`, `AV1`, `HEVC`, `H.264`, `PyroWave`).
package enum StreamCodecPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case av1
    case hevc
    case h264
    case pyrowave
}

/// Chroma subsampling override (`D-103`: `4:2:0` default or `4:4:4`).
package enum StreamColorPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case yuv420 = "420"
    case yuv444 = "444"
}

/// HDR10 override (`D-103`: `Auto`, `On (HDR10)`, `Off (SDR)`).
package enum StreamHdrPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case on
    case off
}

/// Sound format override (`D-103`, `D-110`): `Auto`, `Stereo`, `5.1 surround`, `7.1 surround`.
/// `.mute` is retired from user-selectable pickers (`selectableCases`) and retained
/// strictly for backward-compatible JSON decoding so `audioChannels: 0` is never emitted as mute.
package enum StreamAudioPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case stereo
    case surround51
    case surround71
    case mute

    /// The 4 canonical user-selectable sound format presets (`DRIFT-007`, `APP-EDGE-10`).
    package static let selectableCases: [StreamAudioPreset] = [.auto, .stereo, .surround51, .surround71]

    package var channels: Int? {
        switch self {
        case .auto, .mute: nil
        case .stereo: 2
        case .surround51: 6
        case .surround71: 8
        }
    }
}

/// 11th stream knob (`D-105`): PC sound capture strategy (Fast Path 1 on Satellite).
package enum StreamSoundStrategyPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case virtualSink = "virtual_sink"
    case loopbackShared = "loopback_shared"
}

/// Session-level display strategy preference (`D-103`, bounded by PC owner's Satellite policy).
package enum StreamDisplayStrategyPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case virtual
    case physical
}

/// Session input mode override (`D-99`, `D-103`).
package enum StreamSessionModePreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case game
    case desktop

    package var sessionInputMode: SessionInputMode? {
        switch self {
        case .auto: nil
        case .game: .game
        case .desktop: .desktop
        }
    }
}

/// Complete resolved 11-knob Stream Settings (`D-103`, `D-105`) used by launch,
/// resume, live mid-stream reconfiguration, and settings UI.
package struct StreamQuickSettings: Codable, Equatable, Sendable {
    package var resolution: StreamResolutionPreset
    package var frameRate: StreamFrameRatePreset
    package var hdr: StreamHdrPreset
    package var bitrate: StreamBitratePreset
    /// Optional explicit manual bitrate cap (`5...250 Mbps`); overrides `bitrate` preset when set.
    package var bitrateMbps: Int?
    package var pacingMode: StreamPacingMode
    package var codec: StreamCodecPreset
    package var color: StreamColorPreset
    package var audio: StreamAudioPreset
    package var soundStrategy: StreamSoundStrategyPreset
    package var displayStrategy: StreamDisplayStrategyPreset
    package var sessionMode: StreamSessionModePreset
    /// Optional Vibepollo `double_refresh` toggle.
    package var doubleRefresh: Bool
    /// Optional quiet per-PC protocol override (`Connection Detail › Advanced › Protocol`).
    package var preferredProtocol: HostProtocolKind?

    package static let defaults = StreamQuickSettings()

    /// Backwards-compatible mirror of `displayStrategy == .virtual`.
    package var virtualDisplay: Bool {
        get { displayStrategy == .virtual }
        set {
            if newValue {
                displayStrategy = .virtual
            } else if displayStrategy == .virtual {
                displayStrategy = .auto
            }
        }
    }

    /// Resolved manual bitrate cap in kbps (`nil` = adaptive `Auto`).
    package var effectiveBitrateKbps: Int? {
        if let explicit = bitrateMbps {
            let clamped = min(max(explicit, StreamBitratePreset.minManualMbps), StreamBitratePreset.maxManualMbps)
            return clamped * 1000
        }
        return bitrate.kbps
    }

    package init(
        resolution: StreamResolutionPreset = .auto,
        frameRate: StreamFrameRatePreset = .auto,
        bitrate: StreamBitratePreset = .auto,
        bitrateMbps: Int? = nil,
        pacingMode: StreamPacingMode = .balanced,
        codec: StreamCodecPreset = .auto,
        color: StreamColorPreset = .yuv420,
        hdr: StreamHdrPreset = .auto,
        audio: StreamAudioPreset = .auto,
        soundStrategy: StreamSoundStrategyPreset = .auto,
        displayStrategy: StreamDisplayStrategyPreset? = nil,
        sessionMode: StreamSessionModePreset = .auto,
        virtualDisplay: Bool = false,
        doubleRefresh: Bool = false,
        preferredProtocol: HostProtocolKind? = nil
    ) {
        self.resolution = resolution
        self.frameRate = frameRate
        self.bitrate = bitrate
        self.bitrateMbps = bitrateMbps.map {
            min(max($0, StreamBitratePreset.minManualMbps), StreamBitratePreset.maxManualMbps)
        }
        self.pacingMode = pacingMode
        self.codec = codec
        self.color = color
        self.hdr = hdr
        self.audio = audio
        self.soundStrategy = soundStrategy
        self.displayStrategy = displayStrategy ?? (virtualDisplay ? .virtual : .auto)
        self.sessionMode = sessionMode
        self.doubleRefresh = doubleRefresh
        self.preferredProtocol = preferredProtocol
    }

    private enum CodingKeys: String, CodingKey {
        case resolution, frameRate, hdr, bitrate, bitrateMbps, pacingMode
        case codec, color, audio, soundStrategy, displayStrategy, sessionMode
        case virtualDisplay, doubleRefresh, preferredProtocol
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedStrategy = try container.decodeIfPresent(StreamDisplayStrategyPreset.self, forKey: .displayStrategy)
        let legacyVirtual = try container.decodeIfPresent(Bool.self, forKey: .virtualDisplay) ?? false
        let rawBitrate = try container.decodeIfPresent(String.self, forKey: .bitrate)
        let decodedBitrate = rawBitrate.flatMap(StreamBitratePreset.decodeLossless)
        let explicitMbps = try container.decodeIfPresent(Int.self, forKey: .bitrateMbps) ?? decodedBitrate?.legacyMbps
        try self.init(
            resolution: container.decodeIfPresent(StreamResolutionPreset.self, forKey: .resolution) ?? .auto,
            frameRate: container.decodeIfPresent(StreamFrameRatePreset.self, forKey: .frameRate) ?? .auto,
            bitrate: decodedBitrate?.preset ?? .auto,
            bitrateMbps: explicitMbps,
            pacingMode: container.decodeIfPresent(StreamPacingMode.self, forKey: .pacingMode) ?? .balanced,
            codec: container.decodeIfPresent(StreamCodecPreset.self, forKey: .codec) ?? .auto,
            color: container.decodeIfPresent(StreamColorPreset.self, forKey: .color) ?? .yuv420,
            hdr: container.decodeIfPresent(StreamHdrPreset.self, forKey: .hdr) ?? .auto,
            audio: container.decodeIfPresent(StreamAudioPreset.self, forKey: .audio) ?? .auto,
            soundStrategy: container.decodeIfPresent(StreamSoundStrategyPreset.self, forKey: .soundStrategy) ?? .auto,
            displayStrategy: decodedStrategy,
            sessionMode: container.decodeIfPresent(StreamSessionModePreset.self, forKey: .sessionMode) ?? .auto,
            virtualDisplay: legacyVirtual,
            doubleRefresh: container.decodeIfPresent(Bool.self, forKey: .doubleRefresh) ?? false,
            preferredProtocol: container.decodeIfPresent(HostProtocolKind.self, forKey: .preferredProtocol)
        )
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(resolution, forKey: .resolution)
        try container.encode(frameRate, forKey: .frameRate)
        try container.encode(hdr, forKey: .hdr)
        try container.encode(bitrate, forKey: .bitrate)
        if let bitrateMbps {
            try container.encode(bitrateMbps, forKey: .bitrateMbps)
        }
        try container.encode(pacingMode, forKey: .pacingMode)
        try container.encode(codec, forKey: .codec)
        try container.encode(color, forKey: .color)
        try container.encode(audio, forKey: .audio)
        try container.encode(soundStrategy, forKey: .soundStrategy)
        try container.encode(displayStrategy, forKey: .displayStrategy)
        try container.encode(sessionMode, forKey: .sessionMode)
        if doubleRefresh {
            try container.encode(doubleRefresh, forKey: .doubleRefresh)
        }
        if let preferredProtocol {
            try container.encode(preferredProtocol, forKey: .preferredProtocol)
        }
    }

    /// Resolves effective Moonlight RTSP `MoonlightStreamConfig` combining user
    /// stream settings with true native display capabilities (up to 240 Hz+ and
    /// non-16:9 native aspect ratios) and host codec support.
    package func resolveMoonlightConfig(
        displayWidth: Int,
        displayHeight: Int,
        displayMaxFps: Int,
        displaySupportsHdr10: Bool,
        deviceSupportsAv1: Bool,
        deviceMaxAudioChannels: Int,
        hostCodecSupport: MoonlightCodecSupport
    ) -> MoonlightStreamConfig {
        var config = MoonlightStreamConfig()
        let dim = resolution.dimensions ?? (max(displayWidth, 640), max(displayHeight, 480))
        config.width = dim.0
        config.height = dim.1
        config.fps = frameRate.fps ?? max(displayMaxFps, 24)
        config.bitrateKbps = effectiveBitrateKbps ?? Self.autoBitrateKbps(
            width: config.width,
            height: config.height,
            fps: config.fps
        )
        config.packetSize = 1392
        config.hdr10 = resolveHdr10(displaySupportsHdr10: displaySupportsHdr10, hostSupportsHdr10: hostCodecSupport.supportsHdr10)
        config.chroma444 = color == .yuv444
        config.videoCodec = resolveMoonlightCodec(
            deviceSupportsAv1: deviceSupportsAv1,
            hostSupport: hostCodecSupport,
            hdr10: config.hdr10
        )
        config.startAudioMuted = audio == .mute
        let rawChannels = audio.channels ?? max(deviceMaxAudioChannels, 2)
        config.audioChannels = (audio == .mute) ? 2 : max(rawChannels, 2)
        config.audioChannelMask = MoonlightStreamConfig.surroundMask(for: config.audioChannels)
        config.enableRfi = true
        return config
    }

    private func resolveHdr10(displaySupportsHdr10: Bool, hostSupportsHdr10: Bool) -> Bool {
        switch hdr {
        case .on: hostSupportsHdr10
        case .off: false
        case .auto: displaySupportsHdr10 && hostSupportsHdr10
        }
    }

    private func resolveMoonlightCodec(
        deviceSupportsAv1: Bool,
        hostSupport: MoonlightCodecSupport,
        hdr10: Bool
    ) -> MoonlightVideoCodec {
        switch codec {
        case .av1:
            return deviceSupportsAv1 && hostSupport.supportsAv1 ? .av1 : .hevc
        case .hevc:
            return hostSupport.supportsHevc ? .hevc : .h264
        case .h264:
            return hdr10 && hostSupport.supportsHevc ? .hevc : .h264
        case .auto, .pyrowave:
            if deviceSupportsAv1, hostSupport.supportsAv1, !hdr10 || hostSupport.contains(.av1Main10) {
                return .av1
            }
            if hostSupport.supportsHevc || hdr10 {
                return .hevc
            }
            return .h264
        }
    }

    package static func autoBitrateKbps(width: Int, height: Int, fps: Int) -> Int {
        let pixels = width * height
        if pixels >= 3840 * 2160 {
            return fps >= 100 ? 100_000 : 65000
        }
        if pixels >= 2560 * 1440 {
            return fps >= 100 ? 60000 : 40000
        }
        return fps >= 100 ? 40000 : 25000
    }
}
