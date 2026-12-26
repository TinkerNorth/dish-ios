// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation
import Security
import VideoToolbox

/// Display geometry and refresh ceiling read on the scene side and carried into
/// `POST /api/screen` `viewer` requests.
package struct ScreenDisplayMetrics: Equatable, Sendable {
    package var widthPx: Int
    package var heightPx: Int
    package var maxFps: Int

    package init(widthPx: Int = 1920, heightPx: Int = 1080, maxFps: Int = 60) {
        self.widthPx = max(widthPx, 320)
        self.heightPx = max(heightPx, 240)
        self.maxFps = max(maxFps, 30)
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
        display: ScreenDisplayMetrics
    ) -> ScreenViewerDescription {
        let videoCaps = supportedVideoCodecs().map { codec in
            ScreenViewerVideoCapability(
                codec: codec,
                maxWidth: display.widthPx,
                maxHeight: display.heightPx,
                maxFps: display.maxFps
            )
        }
        return ScreenViewerDescription(
            port: Int(port),
            salt: hexEncodeLower(viewerSalt),
            video: videoCaps,
            display: ScreenViewerDisplay(
                width: display.widthPx,
                height: display.heightPx,
                refreshHz: display.maxFps
            ),
            audio: ScreenViewerAudioCapability(),
            aead: supportedAeads()
        )
    }

    private static func sysctlBool(_ name: String) -> Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rc = name.withCString { sysctlbyname($0, &value, &size, nil, 0) }
        return rc == 0 && value != 0
    }
}
