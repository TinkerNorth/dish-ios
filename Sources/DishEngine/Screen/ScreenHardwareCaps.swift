// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AVFoundation
import CoreMedia
import Darwin
import DishCore
import Foundation
import Security
import VideoToolbox

/// Display geometry, refresh ceiling, EDR headroom, and tvOS Match Dynamic Range
/// state read on the scene side and carried into `POST /api/screen` `viewer` requests.
package struct ScreenDisplayMetrics: Equatable, Sendable {
    package var widthPx: Int
    package var heightPx: Int
    package var maxFps: Int
    /// Maximum potential EDR headroom (`UIScreen.potentialEDRHeadroom`); `<= 1.0` on SDR-only displays.
    package var maxEdrHeadroom: Double
    /// Optional peak luminance estimate in nits when the display supports HDR10/EDR.
    package var maxLuminanceNits: Int?
    /// True on Apple TV when `AVDisplayManager.isDisplayCriteriaMatchingEnabled`
    /// is enabled (even while UI is in 4K SDR before switching to HDR10!).
    package var displayCriteriaMatchingEnabled: Bool

    package var supportsHdr10Display: Bool {
        maxEdrHeadroom > 1.0 || displayCriteriaMatchingEnabled
    }

    package init(
        widthPx: Int = 1920,
        heightPx: Int = 1080,
        maxFps: Int = 60,
        maxEdrHeadroom: Double = 1.0,
        maxLuminanceNits: Int? = nil,
        displayCriteriaMatchingEnabled: Bool = false
    ) {
        self.widthPx = max(widthPx, 320)
        self.heightPx = max(heightPx, 240)
        self.maxFps = max(maxFps, 30)
        self.maxEdrHeadroom = max(maxEdrHeadroom, 1.0)
        self.maxLuminanceNits = maxLuminanceNits
        self.displayCriteriaMatchingEnabled = displayCriteriaMatchingEnabled
    }
}

/// Hardware feature probes used when describing this device as a Protocol 6/7
/// screen/sound viewer.
package enum ScreenHardwareCaps {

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

    /// True when both the device display can output HDR10 (EDR > 1.0 or tvOS
    /// Match Dynamic Range) and VideoToolbox supports 10-bit hardware decode for `codec`.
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
        if display.maxEdrHeadroom <= 1.0 {
            return 1000
        }
        return max(200, min(Int((display.maxEdrHeadroom * 100.0).rounded()), 4000))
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

    /// Builds the `viewer` block for `POST /api/screen`.
    package static func viewerDescription(
        port: UInt16,
        viewerSalt: Data,
        display: ScreenDisplayMetrics,
        link: ViewerLinkKind = .wifi,
        cursor: Bool? = true,
        maxAudioChannels: Int? = nil,
        hevcHardwareDecode: Bool? = nil,
        av1HardwareDecode: Bool? = nil,
        hevc444HardwareDecode: Bool? = nil
    ) -> ScreenViewerDescription {
        let hasAv1 = av1HardwareDecode ?? supportsHardwareAv1()
        let hasHevc = hevcHardwareDecode ?? VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let videoCaps = buildVideoCapabilities(
            display: display,
            hasAv1: hasAv1,
            hasHevc: hasHevc,
            hevc444HardwareDecode: hevc444HardwareDecode
        )
        let advertiseDisplayHdr10 = (hasHevc || hasAv1) && display.supportsHdr10Display
        let audioChannels = maxAudioChannels ?? maxAudioOutputChannels()
        return ScreenViewerDescription(
            port: Int(port),
            salt: hexEncodeLower(viewerSalt),
            video: videoCaps,
            display: ScreenViewerDisplay(
                width: display.widthPx,
                height: display.heightPx,
                refreshHz: display.maxFps,
                hdr10: advertiseDisplayHdr10,
                maxLuminanceNits: advertiseDisplayHdr10 ? estimatedMaxLuminanceNits(for: display) : nil
            ),
            audio: ScreenViewerAudioCapability(codecs: ["opus"], maxChannels: audioChannels),
            aead: supportedAeads(),
            link: link.wireName,
            cursor: cursor
        )
    }

    private static func buildVideoCapabilities(
        display: ScreenDisplayMetrics,
        hasAv1: Bool,
        hasHevc: Bool,
        hevc444HardwareDecode: Bool?
    ) -> [ScreenViewerVideoCapability] {
        var codecs: [ScreenVideoCodec] = []
        if hasAv1 {
            codecs.append(.av1)
        }
        if hasHevc {
            codecs.append(.hevc)
        }
        codecs.append(.h264)
        return codecs.map { codec in
            let supports444 = supportsHardwareChroma444(
                for: codec,
                hevc444HardwareDecode: hevc444HardwareDecode ?? (hasHevc && hasAv1)
            )
            return ScreenViewerVideoCapability(
                codec: codec.rawValue,
                maxWidth: display.widthPx,
                maxHeight: display.heightPx,
                maxFps: display.maxFps,
                hdr10: shouldAdvertiseHdr10(
                    for: codec,
                    display: display,
                    hevcHardwareDecode: hasHevc,
                    av1HardwareDecode: hasAv1
                ),
                chroma: supports444 ? ["420", "444"] : ["420"]
            )
        }
    }

    private static func sysctlBool(_ name: String) -> Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rc = name.withCString { sysctlbyname($0, &value, &size, nil, 0) }
        return rc == 0 && value != 0
    }
}
