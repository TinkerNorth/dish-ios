// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation
import Security
import VideoToolbox

/// Display geometry, refresh ceiling, and EDR headroom read on the scene side
/// and carried into `POST /api/screen` `viewer` requests.
package struct ScreenDisplayMetrics: Equatable, Sendable {
    package var widthPx: Int
    package var heightPx: Int
    package var maxFps: Int
    /// Maximum potential EDR headroom (`UIScreen.potentialEDRHeadroom`); `<= 1.0` on SDR-only displays.
    package var maxEdrHeadroom: Double
    /// Optional peak luminance estimate in nits when the display supports HDR10/EDR.
    package var maxLuminanceNits: Int?

    package var supportsHdr10Display: Bool {
        maxEdrHeadroom > 1.0
    }

    package init(
        widthPx: Int = 1920,
        heightPx: Int = 1080,
        maxFps: Int = 60,
        maxEdrHeadroom: Double = 1.0,
        maxLuminanceNits: Int? = nil
    ) {
        self.widthPx = max(widthPx, 320)
        self.heightPx = max(heightPx, 240)
        self.maxFps = max(maxFps, 30)
        self.maxEdrHeadroom = max(maxEdrHeadroom, 1.0)
        self.maxLuminanceNits = maxLuminanceNits
    }
}

/// Hardware feature probes used when describing this device as a protocol 6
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

    /// Video codecs this device can decode via VideoToolbox.
    /// HEVC hardware decode is preferred first when supported, with H.264 always offered.
    package static func supportedVideoCodecs() -> [String] {
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) {
            return [ScreenVideoCodec.hevc.rawValue, ScreenVideoCodec.h264.rawValue]
        }
        return [ScreenVideoCodec.h264.rawValue]
    }

    /// True when VideoToolbox exposes 10-bit hardware decode for `codec` (HEVC Main10).
    package static func supportsHdr10Decode(for codec: ScreenVideoCodec) -> Bool {
        switch codec {
        case .hevc:
            VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        case .h264:
            false
        }
    }

    /// True when both the device display has EDR headroom (`> 1.0`) and VideoToolbox
    /// supports 10-bit hardware decode for `codec`.
    package static func shouldAdvertiseHdr10(
        for codec: ScreenVideoCodec,
        display: ScreenDisplayMetrics,
        hevcHardwareDecode: Bool? = nil
    ) -> Bool {
        guard display.supportsHdr10Display else { return false }
        switch codec {
        case .hevc:
            return hevcHardwareDecode ?? VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        case .h264:
            return false
        }
    }

    /// Peak luminance estimate in nits for `viewer.display.maxLuminanceNits` when EDR > 1.0.
    package static func estimatedMaxLuminanceNits(for display: ScreenDisplayMetrics) -> Int? {
        if let explicit = display.maxLuminanceNits, explicit > 0 {
            return explicit
        }
        guard display.supportsHdr10Display else { return nil }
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
        cursor: Bool? = nil,
        hevcHardwareDecode: Bool? = nil
    ) -> ScreenViewerDescription {
        let hasHevc = hevcHardwareDecode ?? VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let codecs: [ScreenVideoCodec] = hasHevc ? [.hevc, .h264] : [.h264]
        let videoCaps = codecs.map { codec in
            ScreenViewerVideoCapability(
                codec: codec.rawValue,
                maxWidth: display.widthPx,
                maxHeight: display.heightPx,
                maxFps: display.maxFps,
                hdr10: shouldAdvertiseHdr10(for: codec, display: display, hevcHardwareDecode: hasHevc)
            )
        }
        let advertiseDisplayHdr10 = shouldAdvertiseHdr10(for: .hevc, display: display, hevcHardwareDecode: hasHevc)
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
            audio: ScreenViewerAudioCapability(),
            aead: supportedAeads(),
            cursor: cursor
        )
    }

    private static func sysctlBool(_ name: String) -> Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rc = name.withCString { sysctlbyname($0, &value, &size, nil, 0) }
        return rc == 0 && value != 0
    }
}
