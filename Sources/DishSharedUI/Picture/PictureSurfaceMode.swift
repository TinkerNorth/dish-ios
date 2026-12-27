// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import Foundation
import Metal
import QuartzCore

/// Resolved Metal layer and shader configuration for one decoded video frame.
/// Selects 8-bit BT.709 SDR (4:2:0 NV12 or 4:4:4), 10-bit BT.2020 PQ HDR10
/// (4:2:0 P010 or 4:4:4 10-bit via `preferredDynamicRange = .high` +
/// `toneMapMode = .never` + `CGColorSpace.itur_2100_PQ` + `.bgr10a2Unorm`),
/// or BT.2020 PQ -> BT.709 SDR tone-mapping fallback on SDR-only displays.
package struct PictureMetalSurfaceMode: Equatable, Sendable {
    package let layerPixelFormat: MTLPixelFormat
    package let wantsExtendedDynamicRange: Bool
    package let usesPqColorSpace: Bool
    package let usesTenBitInput: Bool
    package let isChroma444: Bool
    package let toneMapsHdrToSdr: Bool

    package init(
        layerPixelFormat: MTLPixelFormat,
        wantsExtendedDynamicRange: Bool,
        usesPqColorSpace: Bool,
        usesTenBitInput: Bool,
        isChroma444: Bool = false,
        toneMapsHdrToSdr: Bool
    ) {
        self.layerPixelFormat = layerPixelFormat
        self.wantsExtendedDynamicRange = wantsExtendedDynamicRange
        self.usesPqColorSpace = usesPqColorSpace
        self.usesTenBitInput = usesTenBitInput
        self.isChroma444 = isChroma444
        self.toneMapsHdrToSdr = toneMapsHdrToSdr
    }

    package static var defaultPreferBgr10a2: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    package static let sdr = PictureMetalSurfaceMode(
        layerPixelFormat: .bgra8Unorm,
        wantsExtendedDynamicRange: false,
        usesPqColorSpace: false,
        usesTenBitInput: false,
        isChroma444: false,
        toneMapsHdrToSdr: false
    )

    package static func resolve(
        pixelFormat: OSType,
        isHdr10Flag: Bool,
        edrHeadroom: CGFloat,
        preferBgr10a2: Bool = defaultPreferBgr10a2
    ) -> PictureMetalSurfaceMode {
        let tenBit = pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || pixelFormat == kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        let chroma444 = pixelFormat == kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange
            || pixelFormat == kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        guard tenBit || isHdr10Flag else {
            return PictureMetalSurfaceMode(
                layerPixelFormat: .bgra8Unorm,
                wantsExtendedDynamicRange: false,
                usesPqColorSpace: false,
                usesTenBitInput: false,
                isChroma444: chroma444,
                toneMapsHdrToSdr: false
            )
        }
        if edrHeadroom > 1.0 {
            return PictureMetalSurfaceMode(
                layerPixelFormat: preferBgr10a2 ? .bgr10a2Unorm : .rgba16Float,
                wantsExtendedDynamicRange: true,
                usesPqColorSpace: true,
                usesTenBitInput: tenBit,
                isChroma444: chroma444,
                toneMapsHdrToSdr: false
            )
        }
        return PictureMetalSurfaceMode(
            layerPixelFormat: .bgra8Unorm,
            wantsExtendedDynamicRange: false,
            usesPqColorSpace: false,
            usesTenBitInput: tenBit,
            isChroma444: chroma444,
            toneMapsHdrToSdr: true
        )
    }
}
