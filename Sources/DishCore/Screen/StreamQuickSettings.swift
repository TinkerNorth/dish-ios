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

/// Resolution cap for Stream Quick Settings (`Auto` = match display natively).
package enum StreamResolutionPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case p720
    case p1080
    case p1440
    case p4k

    package var dimensions: (width: Int, height: Int)? {
        switch self {
        case .auto: nil
        case .p720: (1280, 720)
        case .p1080: (1920, 1080)
        case .p1440: (2560, 1440)
        case .p4k: (3840, 2160)
        }
    }
}

/// Frame-rate cap for Stream Quick Settings (`Auto` = match display refresh).
package enum StreamFrameRatePreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case fps30
    case fps60
    case fps90
    case fps120

    package var fps: Int? {
        switch self {
        case .auto: nil
        case .fps30: 30
        case .fps60: 60
        case .fps90: 90
        case .fps120: 120
        }
    }
}

/// Bitrate cap in Mbps (`Auto` = adaptive / display-tier default).
package enum StreamBitratePreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case mbps10
    case mbps20
    case mbps35
    case mbps50
    case mbps80
    case mbps120

    package var kbps: Int? {
        switch self {
        case .auto: nil
        case .mbps10: 10000
        case .mbps20: 20000
        case .mbps35: 35000
        case .mbps50: 50000
        case .mbps80: 80000
        case .mbps120: 120_000
        }
    }

    /// Steps one tier down for the actionable ">5% loss -> Lower bitrate" quick fix.
    package var steppedDown: StreamBitratePreset {
        switch self {
        case .mbps120: .mbps80
        case .mbps80: .mbps50
        case .mbps50: .mbps35
        case .mbps35: .mbps20
        case .mbps20, .mbps10: .mbps10
        case .auto: .mbps20
        }
    }
}

/// Video codec override (`Auto` = AV1 if hardware + host support -> HEVC -> H.264).
package enum StreamCodecPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case av1
    case hevc
    case h264
}

/// HDR10 override (`Auto` = enable HDR10 when both display & host support it).
package enum StreamHdrPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case on
    case off
}

/// Audio channel layout override (`Auto` = match output hardware 2.0/5.1/7.1).
package enum StreamAudioPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case stereo
    case surround51
    case surround71
    case mute

    package var channels: Int? {
        switch self {
        case .auto: nil
        case .stereo: 2
        case .surround51: 6
        case .surround71: 8
        case .mute: 0
        }
    }
}

/// D-101 6-control per-PC Stream Quick Settings (ALL 6 default to `.auto`).
package struct StreamQuickSettings: Codable, Equatable, Sendable {
    package var resolution: StreamResolutionPreset
    package var frameRate: StreamFrameRatePreset
    package var bitrate: StreamBitratePreset
    package var codec: StreamCodecPreset
    package var hdr: StreamHdrPreset
    package var audio: StreamAudioPreset
    /// Optional Apollo/Vibepollo/Satellite virtual display toggle.
    package var virtualDisplay: Bool
    /// Optional Vibepollo `double_refresh` toggle.
    package var doubleRefresh: Bool
    /// Optional quiet per-PC protocol override (`Connection Detail › Advanced › Protocol`).
    package var preferredProtocol: HostProtocolKind?

    package static let defaults = StreamQuickSettings()

    package init(
        resolution: StreamResolutionPreset = .auto,
        frameRate: StreamFrameRatePreset = .auto,
        bitrate: StreamBitratePreset = .auto,
        codec: StreamCodecPreset = .auto,
        hdr: StreamHdrPreset = .auto,
        audio: StreamAudioPreset = .auto,
        virtualDisplay: Bool = false,
        doubleRefresh: Bool = false,
        preferredProtocol: HostProtocolKind? = nil
    ) {
        self.resolution = resolution
        self.frameRate = frameRate
        self.bitrate = bitrate
        self.codec = codec
        self.hdr = hdr
        self.audio = audio
        self.virtualDisplay = virtualDisplay
        self.doubleRefresh = doubleRefresh
        self.preferredProtocol = preferredProtocol
    }

    /// Resolves effective Moonlight RTSP `MoonlightStreamConfig` combining user
    /// quick settings with display capabilities and host codec support.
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
        let dim = resolution.dimensions ?? (max(displayWidth, 1280), max(displayHeight, 720))
        config.width = dim.0
        config.height = dim.1
        config.fps = frameRate.fps ?? max(displayMaxFps, 60)
        config.bitrateKbps = bitrate.kbps ?? Self.autoBitrateKbps(width: config.width, height: config.height, fps: config.fps)
        config.packetSize = 1392
        config.hdr10 = resolveHdr10(displaySupportsHdr10: displaySupportsHdr10, hostSupportsHdr10: hostCodecSupport.supportsHdr10)
        config.videoCodec = resolveMoonlightCodec(
            deviceSupportsAv1: deviceSupportsAv1,
            hostSupport: hostCodecSupport,
            hdr10: config.hdr10
        )
        let rawChannels = audio.channels ?? max(deviceMaxAudioChannels, 2)
        config.audioChannels = max(rawChannels, 2)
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
        case .auto:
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
