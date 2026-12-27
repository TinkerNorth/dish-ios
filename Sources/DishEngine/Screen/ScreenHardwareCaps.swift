// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AVFoundation
import CoreMedia
import Darwin
import DishCore
import Foundation
import Security
import VideoToolbox

/// Display geometry, refresh ceiling, EDR headroom, `AVPlayer.availableHDRModes`,
/// and tvOS Match Dynamic Range state read on the scene side and carried into
/// `POST /api/screen` `viewer` offers and Moonlight launch/resume configs (`D-103`).
package struct ScreenDisplayMetrics: Equatable, Sendable {
    package var widthPx: Int
    package var heightPx: Int
    package var maxFps: Int
    /// Maximum potential EDR headroom (`UIScreen.potentialEDRHeadroom`); `<= 1.0` on SDR-only displays.
    package var maxEdrHeadroom: Double
    /// Live current EDR headroom (`UIScreen.currentEDRHeadroom`).
    package var currentEdrHeadroom: Double
    /// Optional peak luminance estimate in nits when the display supports HDR10/EDR.
    package var maxLuminanceNits: Int?
    /// True on Apple TV when `AVDisplayManager.isDisplayCriteriaMatchingEnabled`
    /// is enabled (even while UI is in 4K SDR before switching to HDR10!).
    package var displayCriteriaMatchingEnabled: Bool
    /// Supported HDR modes probed via `AVPlayer.availableHDRModes` (`"hdr10"`, `"hlg"`, `"dolbyVision"`).
    package var hdrModes: [String]

    package var supportsHdr10Display: Bool {
        maxEdrHeadroom > 1.0
            || currentEdrHeadroom > 1.0
            || displayCriteriaMatchingEnabled
            || hdrModes.contains("hdr10")
            || hdrModes.contains("dolbyVision")
    }

    package var supportsHlgDisplay: Bool {
        hdrModes.contains("hlg")
    }

    package init(
        widthPx: Int = 1920,
        heightPx: Int = 1080,
        maxFps: Int = 60,
        maxEdrHeadroom: Double = 1.0,
        currentEdrHeadroom: Double = 1.0,
        maxLuminanceNits: Int? = nil,
        displayCriteriaMatchingEnabled: Bool = false,
        hdrModes: [String] = []
    ) {
        self.widthPx = max(widthPx, 320)
        self.heightPx = max(heightPx, 240)
        self.maxFps = max(maxFps, 24)
        self.maxEdrHeadroom = max(maxEdrHeadroom, 1.0)
        self.currentEdrHeadroom = max(currentEdrHeadroom, 1.0)
        self.maxLuminanceNits = maxLuminanceNits
        self.displayCriteriaMatchingEnabled = displayCriteriaMatchingEnabled
        self.hdrModes = hdrModes
    }
}

/// Hardware feature probes used when describing this device as a Protocol 6/7
/// screen/sound viewer.
package enum ScreenHardwareCaps {

    /// Probes Apple's iOS 26 / tvOS 26 HDR playback eligibility cleanly
    /// on both iOS/iPadOS and tvOS (`D-103`).
    package static func availableHdrModes() -> [String] {
        AVPlayer.eligibleForHDRPlayback ? ["hdr10", "hlg"] : []
    }

    /// True when the CPU exposes hardware AES instructions (`FEAT_AES` on ARM64
    /// or `hw.optional.aes` on x86_64). Contract §Stream crypto: offer AES-256-GCM
    /// first only on hardware-AES devices; otherwise offer ChaCha20-Poly1305 only.
    package static func supportsHardwareAES() -> Bool {
        if sysctlBool("hw.optional.arm.FEAT_AES") {
            return true
        }
        return sysctlBool("hw.optional.aes")
    }

    /// Ordered AEAD preference list for `viewer.aead`.
    package static func supportedAeads() -> [String] {
        supportsHardwareAES()
            ? [MediaAead.aes256Gcm.rawValue, MediaAead.chacha20Poly1305.rawValue]
            : [MediaAead.chacha20Poly1305.rawValue]
    }

    /// True when VideoToolbox exposes hardware AV1 decode (A17 Pro / Apple TV 4K 4th gen+).
    package static func supportsHardwareAv1() -> Bool {
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
    }

    /// Video codecs this device can decode via VideoToolbox.
    /// Hardware AV1 > HEVC > H.264 when supported.
    package static func supportedVideoCodecs(
        av1HardwareDecode: Bool? = nil,
        hevcHardwareDecode: Bool? = nil
    ) -> [String] {
        var codecs: [String] = []
        if av1HardwareDecode ?? supportsHardwareAv1() {
            codecs.append(ScreenVideoCodec.av1.rawValue)
        }
        if hevcHardwareDecode ?? VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) {
            codecs.append(ScreenVideoCodec.hevc.rawValue)
        }
        codecs.append(ScreenVideoCodec.h264.rawValue)
        return codecs
    }

    /// True when VideoToolbox exposes hardware HEVC 4:4:4 RExt decode
    /// (A17 Pro / M-series / Apple TV 4K 4th gen+; avoids CPU software fallback
    /// on A14/A15 Apple TV 4K 2nd/3rd gen!).
    package static func supportsHardwareChroma444(
        for codec: ScreenVideoCodec,
        hevc444HardwareDecode: Bool? = nil
    ) -> Bool {
        guard codec == .hevc else { return false }
        return hevc444HardwareDecode ?? (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) && supportsHardwareAv1())
    }

    /// True when VideoToolbox exposes 10-bit hardware decode for `codec` (AV1 / HEVC Main10).
    package static func supportsHdr10Decode(for codec: ScreenVideoCodec) -> Bool {
        switch codec {
        case .av1:
            supportsHardwareAv1()
        case .hevc:
            VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        case .h264:
            false
        }
    }

    /// True when both the device display can output HDR10 (EDR > 1.0, HDR10 mode,
    /// or tvOS Match Dynamic Range) and VideoToolbox supports 10-bit hardware decode.
    package static func shouldAdvertiseHdr10(
        for codec: ScreenVideoCodec,
        display: ScreenDisplayMetrics,
        hevcHardwareDecode: Bool? = nil,
        av1HardwareDecode: Bool? = nil
    ) -> Bool {
        guard display.supportsHdr10Display else { return false }
        switch codec {
        case .av1:
            return av1HardwareDecode ?? supportsHardwareAv1()
        case .hevc:
            return hevcHardwareDecode ?? VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        case .h264:
            return false
        }
    }

    /// Maximum discrete output channels reported by `AVAudioSession` (`8`, `6`, or `2`).
    package static func maxAudioOutputChannels() -> Int {
        let maxCh = AVAudioSession.sharedInstance().maximumOutputNumberOfChannels
        if maxCh >= 8 {
            return 8
        }
        if maxCh >= 6 {
            return 6
        }
        return 2
    }

    /// Peak luminance estimate in nits for `viewer.display.maxLuminanceNits` when HDR10 is advertised.
    package static func estimatedMaxLuminanceNits(for display: ScreenDisplayMetrics) -> Int? {
        if let explicit = display.maxLuminanceNits, explicit > 0 {
            return explicit
        }
        guard display.supportsHdr10Display else { return nil }
        let headroom = max(display.maxEdrHeadroom, display.currentEdrHeadroom)
        if headroom <= 1.0 {
            return 1000
        }
        return max(200, min(Int((headroom * 100.0).rounded()), 4000))
    }

    /// Mint 16 cryptographically random bytes for a viewer's ephemeral `viewerSalt`.
    package static func randomViewerSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: MediaCrypto.saltBytes)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: .min ... .max)
            }
        }
        return Data(bytes)
    }

    /// Builds the `viewer` block for `POST /api/screen`, honoring resolved
    /// `StreamQuickSettings` without artificially capping native display modes.
    package static func viewerDescription(
        port: UInt16,
        viewerSalt: Data,
        display: ScreenDisplayMetrics,
        link: ViewerLinkKind = .wifi,
        cursor: Bool? = true,
        maxAudioChannels: Int? = nil,
        hevcHardwareDecode: Bool? = nil,
        av1HardwareDecode: Bool? = nil,
        hevc444HardwareDecode: Bool? = nil,
        quickSettings: StreamQuickSettings = .defaults
    ) -> ScreenViewerDescription {
        let hasAv1 = av1HardwareDecode ?? supportsHardwareAv1()
        let hasHevc = hevcHardwareDecode ?? VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let targetDim = quickSettings.resolution.dimensions ?? (display.widthPx, display.heightPx)
        let targetFps = quickSettings.frameRate.fps ?? display.maxFps
        let allowHdr10 = quickSettings.hdr != .off && (hasHevc || hasAv1) && display.supportsHdr10Display
        let videoCaps = buildVideoCapabilities(
            display: display,
            targetWidth: targetDim.0,
            targetHeight: targetDim.1,
            targetFps: targetFps,
            hasAv1: hasAv1,
            hasHevc: hasHevc,
            hevc444HardwareDecode: hevc444HardwareDecode,
            quickSettings: quickSettings
        )
        let hwAudio = maxAudioChannels ?? maxAudioOutputChannels()
        let audioChannels = resolveViewerAudioChannels(requested: quickSettings.audio, hardwareMax: hwAudio)
        return ScreenViewerDescription(
            port: Int(port),
            salt: hexEncodeLower(viewerSalt),
            video: videoCaps,
            display: ScreenViewerDisplay(
                width: targetDim.0,
                height: targetDim.1,
                refreshHz: targetFps,
                hdr10: allowHdr10,
                maxLuminanceNits: allowHdr10 ? estimatedMaxLuminanceNits(for: display) : nil
            ),
            audio: ScreenViewerAudioCapability(codecs: ["opus"], maxChannels: audioChannels),
            aead: supportedAeads(),
            link: link.wireName,
            cursor: cursor
        )
    }

    private static func resolveViewerAudioChannels(requested: StreamAudioPreset, hardwareMax: Int) -> Int {
        switch requested {
        case .auto, .mute: max(hardwareMax, 2)
        case .stereo: 2
        case .surround51: min(6, max(hardwareMax, 6))
        case .surround71: min(8, max(hardwareMax, 8))
        }
    }

    private static func buildVideoCapabilities(
        display: ScreenDisplayMetrics,
        targetWidth: Int,
        targetHeight: Int,
        targetFps: Int,
        hasAv1: Bool,
        hasHevc: Bool,
        hevc444HardwareDecode: Bool?,
        quickSettings: StreamQuickSettings
    ) -> [ScreenViewerVideoCapability] {
        var codecs: [ScreenVideoCodec] = []
        if hasAv1 {
            codecs.append(.av1)
        }
        if hasHevc {
            codecs.append(.hevc)
        }
        codecs.append(.h264)
        codecs = prioritizeCodecs(codecs, preferred: quickSettings.codec)
        return codecs.map { codec in
            let supports444 = supportsHardwareChroma444(
                for: codec,
                hevc444HardwareDecode: hevc444HardwareDecode ?? (hasHevc && hasAv1)
            )
            let hdrAllowed = quickSettings.hdr != .off && shouldAdvertiseHdr10(
                for: codec,
                display: display,
                hevcHardwareDecode: hasHevc,
                av1HardwareDecode: hasAv1
            )
            let chromaList: [String] = if supports444, quickSettings.color == .yuv444 {
                ["444", "420"]
            } else if supports444 {
                ["420", "444"]
            } else {
                ["420"]
            }
            return ScreenViewerVideoCapability(
                codec: codec.rawValue,
                maxWidth: targetWidth,
                maxHeight: targetHeight,
                maxFps: targetFps,
                hdr10: hdrAllowed,
                chroma: chromaList
            )
        }
    }

    private static func prioritizeCodecs(
        _ codecs: [ScreenVideoCodec],
        preferred: StreamCodecPreset
    ) -> [ScreenVideoCodec] {
        let wanted: ScreenVideoCodec? = switch preferred {
        case .av1: .av1
        case .hevc: .hevc
        case .h264: .h264
        case .auto, .pyrowave: nil
        }
        guard let wanted, codecs.contains(wanted) else { return codecs }
        return [wanted] + codecs.filter { $0 != wanted }
    }

    private static func sysctlBool(_ name: String) -> Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rc = name.withCString { sysctlbyname($0, &value, &size, nil, 0) }
        return rc == 0 && value != 0
    }
}
