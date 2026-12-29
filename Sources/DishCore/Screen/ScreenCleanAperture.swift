// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Pure clean-aperture crop calculation stripping macroblock padding
/// (e.g., 1920x1088 -> 1920x1080 or 3840x2176 -> 3840x2160) from decoded
/// video frames without importing `CoreVideo` into `DishCore`.
package struct ScreenCleanAperture: Equatable, Sendable {
    package let visibleWidth: Int
    package let visibleHeight: Int
    package let uvOriginX: Float
    package let uvOriginY: Float
    package let uvSizeX: Float
    package let uvSizeY: Float

    package init(
        visibleWidth: Int,
        visibleHeight: Int,
        uvOriginX: Float,
        uvOriginY: Float,
        uvSizeX: Float,
        uvSizeY: Float
    ) {
        self.visibleWidth = visibleWidth
        self.visibleHeight = visibleHeight
        self.uvOriginX = uvOriginX
        self.uvOriginY = uvOriginY
        self.uvSizeX = uvSizeX
        self.uvSizeY = uvSizeY
    }

    package static func compute(
        cleanX: Double,
        cleanY: Double,
        cleanW: Double,
        cleanH: Double,
        codedWidth: Int,
        codedHeight: Int
    ) -> ScreenCleanAperture {
        guard codedWidth > 0, codedHeight > 0 else {
            return ScreenCleanAperture(
                visibleWidth: max(codedWidth, 0),
                visibleHeight: max(codedHeight, 0),
                uvOriginX: 0,
                uvOriginY: 0,
                uvSizeX: 1,
                uvSizeY: 1
            )
        }
        let codedW = Double(codedWidth)
        let codedH = Double(codedHeight)
        let finite = cleanX.isFinite && cleanY.isFinite && cleanW.isFinite && cleanH.isFinite
        guard finite, cleanW > 0, cleanH > 0 else {
            return ScreenCleanAperture(
                visibleWidth: codedWidth,
                visibleHeight: codedHeight,
                uvOriginX: 0,
                uvOriginY: 0,
                uvSizeX: 1,
                uvSizeY: 1
            )
        }
        let clampedX = min(max(cleanX, 0), codedW - 1)
        let clampedY = min(max(cleanY, 0), codedH - 1)
        let clampedW = min(max(cleanW, 1), codedW - clampedX)
        let clampedH = min(max(cleanH, 1), codedH - clampedY)
        return ScreenCleanAperture(
            visibleWidth: max(Int(clampedW.rounded()), 1),
            visibleHeight: max(Int(clampedH.rounded()), 1),
            uvOriginX: Float(clampedX / codedW),
            uvOriginY: Float(clampedY / codedH),
            uvSizeX: Float(clampedW / codedW),
            uvSizeY: Float(clampedH / codedH)
        )
    }
}
