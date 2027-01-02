// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// One hardware/software encoder entry inside D-103 `capabilities.host.screen.encoders[]`.
package struct HostEncoderDescriptor: Decodable, Equatable, Sendable {
    package var codec: String
    package var maxWidth: Int
    package var maxHeight: Int
    package var hdr10: Bool
    package var chroma444: Bool

    package init(
        codec: String = "",
        maxWidth: Int = 0,
        maxHeight: Int = 0,
        hdr10: Bool = false,
        chroma444: Bool = false
    ) {
        self.codec = codec
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.hdr10 = hdr10
        self.chroma444 = chroma444
    }

    private enum CodingKeys: String, CodingKey {
        case codec, maxWidth, maxHeight, hdr10, chroma444
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        codec = try container.decodeIfPresent(String.self, forKey: .codec) ?? ""
        maxWidth = try container.decodeIfPresent(Int.self, forKey: .maxWidth) ?? 0
        maxHeight = try container.decodeIfPresent(Int.self, forKey: .maxHeight) ?? 0
        hdr10 = try container.decodeIfPresent(Bool.self, forKey: .hdr10) ?? false
        chroma444 = try container.decodeIfPresent(Bool.self, forKey: .chroma444) ?? false
    }
}

/// D-103 capability helpers on `ServerHostScreenCapabilities` used to gate
/// codec, HDR10, 4:4:4 chroma, and refresh-rate pickers by true host caps.
package extension ServerHostScreenCapabilities {
    var hasCapabilityProbe: Bool {
        supported
            || !codecs.isEmpty
            || !encoders.isEmpty
            || hdr10Supported
            || chroma444
            || virtualDisplayMaxRefreshHz > 0
            || physicalMaxRefreshHz > 0
            || !displays.isEmpty
    }

    var effectiveCodecs: Set<String> {
        var out = Set(codecs.map { $0.lowercased() }.filter { !$0.isEmpty })
        for enc in encoders where !enc.codec.isEmpty {
            out.insert(enc.codec.lowercased())
        }
        return out
    }

    func supportsCodec(_ codecName: String) -> Bool {
        let lowered = codecName.lowercased()
        let available = effectiveCodecs
        return available.isEmpty || available.contains(lowered)
    }

    var effectiveHdr10Supported: Bool {
        hdr10Supported || encoders.contains(where: \.hdr10)
    }

    var effectiveChroma444Supported: Bool {
        chroma444 || encoders.contains(where: \.chroma444)
    }

    /// True when the host can encode HEVC 4:4:4 (the 4:4:4 codec VideoToolbox decodes).
    /// Satellite sets top-level `chroma444` as a rollup across all encoders, so
    /// per-encoder `encoders[]` entries take precedence whenever present (`IOS-10`).
    var effectiveHevcChroma444Supported: Bool {
        if !encoders.isEmpty {
            return encoders.contains { $0.codec.lowercased() == "hevc" && $0.chroma444 }
        }
        return chroma444 && supportsCodec("hevc")
    }

    var effectiveMaxRefreshHz: Int {
        let displayMax = displays.map(\.refreshHz).max() ?? 0
        let driverMax = virtualDisplayDriver?.maxRefreshHz ?? 0
        return max(max(virtualDisplayMaxRefreshHz, physicalMaxRefreshHz), max(displayMax, driverMax))
    }
}

/// Intersection of probed local device hardware capabilities and optional host
/// capabilities (`ServerHostScreenCapabilities` or Moonlight `MoonlightCodecSupport`)
/// used by iOS and tvOS Stream Settings pickers (`D-103`).
package struct StreamCapabilityGate: Equatable, Sendable {
    package let supportsAv1: Bool
    package let supportsHevc: Bool
    package let supportsHdr10: Bool
    package let supportsChroma444: Bool
    package let maxRefreshHz: Int

    package init(
        supportsAv1: Bool,
        supportsHevc: Bool,
        supportsHdr10: Bool,
        supportsChroma444: Bool,
        maxRefreshHz: Int
    ) {
        self.supportsAv1 = supportsAv1
        self.supportsHevc = supportsHevc
        self.supportsHdr10 = supportsHdr10
        self.supportsChroma444 = supportsChroma444
        self.maxRefreshHz = max(maxRefreshHz, 30)
    }

    /// The gate of a device whose decoders `device` answers for.
    package static func resolve(
        display: ScreenDisplayMetrics,
        hostScreen: ServerHostScreenCapabilities? = nil,
        moonlightCodecSupport: MoonlightCodecSupport? = nil,
        device: any HardwareCapabilitiesProviding
    ) -> StreamCapabilityGate {
        let av1 = device.supportsHardwareAv1()
        let hevc = device.supportedVideoCodecs().contains(ScreenVideoCodec.hevc.rawValue)
        return resolve(
            display: display,
            hostScreen: hostScreen,
            moonlightCodecSupport: moonlightCodecSupport,
            deviceAv1: av1,
            deviceHevc: hevc,
            deviceChroma444: hevc && device.supportsHardwareChroma444()
        )
    }

    package static func resolve(
        display: ScreenDisplayMetrics,
        hostScreen: ServerHostScreenCapabilities? = nil,
        moonlightCodecSupport: MoonlightCodecSupport? = nil,
        deviceAv1: Bool? = nil,
        deviceHevc: Bool? = nil,
        deviceChroma444: Bool? = nil
    ) -> StreamCapabilityGate {
        let localAv1 = deviceAv1 ?? ScreenHardwareCaps.supportsHardwareAv1()
        let localHevc = deviceHevc
            ?? ScreenHardwareCaps.supportedVideoCodecs(av1HardwareDecode: localAv1).contains(ScreenVideoCodec.hevc.rawValue)
        let localHdr10 = display.supportsHdr10Display && (localHevc || localAv1)
        let local444 = localHevc && (deviceChroma444 ?? ScreenHardwareCaps.supportsHardwareChroma444(for: .hevc))
        var av1 = localAv1
        var hevc = localHevc
        var hdr10 = localHdr10
        var chroma444 = local444
        var maxHz = max(display.maxFps, 30)

        if let hostScreen, hostScreen.hasCapabilityProbe {
            if !hostScreen.effectiveCodecs.isEmpty {
                av1 = av1 && hostScreen.supportsCodec("av1")
                hevc = hevc && hostScreen.supportsCodec("hevc")
            }
            hdr10 = hdr10 && hostScreen.effectiveHdr10Supported
            chroma444 = chroma444 && hevc && hostScreen.effectiveHevcChroma444Supported
            if hostScreen.effectiveMaxRefreshHz > 0 {
                maxHz = min(maxHz, hostScreen.effectiveMaxRefreshHz)
            }
        } else if let ml = moonlightCodecSupport {
            av1 = av1 && ml.supportsAv1
            hevc = hevc && ml.supportsHevc
            hdr10 = hdr10 && ml.supportsHdr10
            chroma444 = chroma444 && hevc && ml.supportsHevcChroma444
        }
        return StreamCapabilityGate(
            supportsAv1: av1,
            supportsHevc: hevc,
            supportsHdr10: hdr10,
            supportsChroma444: chroma444,
            maxRefreshHz: maxHz
        )
    }

    /// Allowed video codecs in UI pickers. PyroWave is ALWAYS excluded because
    /// `VideoToolboxDecoder` does not implement PyroWave decoding.
    package var allowedCodecs: [StreamCodecPreset] {
        var out: [StreamCodecPreset] = [.auto]
        if supportsAv1 {
            out.append(.av1)
        }
        if supportsHevc {
            out.append(.hevc)
        }
        out.append(.h264)
        return out
    }

    package var allowedHdrModes: [StreamHdrPreset] {
        supportsHdr10 ? [.auto, .on, .off] : [.auto, .off]
    }

    package var allowedColorModes: [StreamColorPreset] {
        supportsChroma444 ? [.yuv420, .yuv444] : [.yuv420]
    }

    package var allowedFrameRates: [StreamFrameRatePreset] {
        StreamFrameRatePreset.allCases.filter { preset in
            guard let fps = preset.fps else { return true }
            return fps <= maxRefreshHz
        }
    }
}
