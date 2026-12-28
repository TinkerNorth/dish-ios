// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Aspect-fitted video rect inside the drawable view (pure `Double`, zero `CoreGraphics`).
package struct FittedViewportRect: Equatable, Sendable {
    package let originX: Double
    package let originY: Double
    package let width: Double
    package let height: Double

    package init(originX: Double, originY: Double, width: Double, height: Double) {
        self.originX = originX
        self.originY = originY
        self.width = width
        self.height = height
    }
}

/// Pure `Foundation`-only persistent pinch-zoom and pan viewport mapper (`D-108`).
/// Computes aspect-fitted video rect inside the drawable view, clamps pan offsets
/// so the picture never drifts past the viewport edges, maps screen points to
/// exact normalized `[0, 1]` stream coordinates (`< 0.5 px` round-trip error),
/// and produces the 4-float Metal shader zoom/pan uniform.
package struct ViewportCoordinateMapper: Equatable, Sendable {
    package static let minZoom: Double = 1.0
    package static let maxZoom: Double = 4.0

    package private(set) var zoom: Double
    /// Normalized pan offset in video-space (`-maxPan ... +maxPan`), `0` centered.
    package private(set) var panX: Double
    package private(set) var panY: Double

    package init(zoom: Double = 1.0, panX: Double = 0.0, panY: Double = 0.0) {
        self.zoom = Self.clampZoom(zoom)
        self.panX = 0
        self.panY = 0
        setPan(panX: panX, panY: panY)
    }

    package var isZoomed: Bool {
        zoom > 1.001
    }

    package mutating func reset() {
        zoom = 1.0
        panX = 0.0
        panY = 0.0
    }

    package mutating func setZoom(_ nextZoom: Double) {
        zoom = Self.clampZoom(nextZoom)
        clampPanInPlace()
    }

    /// Anchored pinch zoom keeping `anchorX`/`anchorY` (in `0...1` view coords) stationary.
    package mutating func applyPinch(
        scaleFactor: Double,
        anchorViewX: Double,
        anchorViewY: Double,
        viewWidth: Double,
        viewHeight: Double,
        videoWidth: Double,
        videoHeight: Double
    ) {
        let before = screenToVideo(
            screenX: anchorViewX * viewWidth,
            screenY: anchorViewY * viewHeight,
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            videoWidth: videoWidth,
            videoHeight: videoHeight
        )
        zoom = Self.clampZoom(zoom * scaleFactor)
        let after = screenToVideo(
            screenX: anchorViewX * viewWidth,
            screenY: anchorViewY * viewHeight,
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            videoWidth: videoWidth,
            videoHeight: videoHeight
        )
        panX += (after.x - before.x) * 2.0 * zoom
        panY += (after.y - before.y) * 2.0 * zoom
        clampPanInPlace()
    }

    package mutating func panBy(
        deltaScreenX: Double,
        deltaScreenY: Double,
        viewWidth: Double,
        viewHeight: Double,
        videoWidth: Double,
        videoHeight: Double
    ) {
        guard isZoomed else { return }
        let fitted = aspectFitRect(
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            videoWidth: videoWidth,
            videoHeight: videoHeight
        )
        guard fitted.width > 0, fitted.height > 0 else { return }
        panX += (deltaScreenX / fitted.width) * 2.0
        panY -= (deltaScreenY / fitted.height) * 2.0
        clampPanInPlace()
    }

    package mutating func setPan(panX: Double, panY: Double) {
        self.panX = panX
        self.panY = panY
        clampPanInPlace()
    }

    /// Maps a point in view coordinates (`0...viewWidth`, `0...viewHeight`, origin top-left)
    /// to clamped normalized video coordinates (`0...1`, origin top-left).
    package func screenToVideo(
        screenX: Double,
        screenY: Double,
        viewWidth: Double,
        viewHeight: Double,
        videoWidth: Double,
        videoHeight: Double
    ) -> (x: Double, y: Double) {
        let fitted = aspectFitRect(
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            videoWidth: videoWidth,
            videoHeight: videoHeight
        )
        guard fitted.width > 0, fitted.height > 0 else { return (0.5, 0.5) }
        // View-normalized relative to the fitted video quad center (-1...+1, Y down).
        let relX = ((screenX - fitted.originX) / fitted.width) * 2.0 - 1.0
        let relY = ((screenY - fitted.originY) / fitted.height) * 2.0 - 1.0
        // Undo Metal vertex transform: ndc = fitted * zoom + pan (panY is Y-up in Metal NDC).
        let unzoomedX = (relX - panX) / zoom
        let unzoomedY = (relY + panY) / zoom
        let normX = min(max((unzoomedX + 1.0) * 0.5, 0.0), 1.0)
        let normY = min(max((unzoomedY + 1.0) * 0.5, 0.0), 1.0)
        return (normX, normY)
    }

    /// Inverse of `screenToVideo`: maps normalized `[0, 1]` video coords back to view points.
    package func videoToScreen(
        normX: Double,
        normY: Double,
        viewWidth: Double,
        viewHeight: Double,
        videoWidth: Double,
        videoHeight: Double
    ) -> (x: Double, y: Double) {
        let fitted = aspectFitRect(
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            videoWidth: videoWidth,
            videoHeight: videoHeight
        )
        let centeredX = (normX * 2.0 - 1.0) * zoom + panX
        let centeredY = (normY * 2.0 - 1.0) * zoom - panY
        let screenX = fitted.originX + ((centeredX + 1.0) * 0.5) * fitted.width
        let screenY = fitted.originY + ((centeredY + 1.0) * 0.5) * fitted.height
        return (screenX, screenY)
    }

    /// Returns Metal vertex shader zoom/pan uniform (`panY` is Y-up in NDC).
    package func metalUniform() -> (zoom: Float, panX: Float, panY: Float) {
        (Float(zoom), Float(panX), Float(panY))
    }

    package func aspectFitRect(
        viewWidth: Double,
        viewHeight: Double,
        videoWidth: Double,
        videoHeight: Double
    ) -> FittedViewportRect {
        guard viewWidth > 0, viewHeight > 0 else {
            return FittedViewportRect(originX: 0, originY: 0, width: 0, height: 0)
        }
        guard videoWidth > 0, videoHeight > 0 else {
            return FittedViewportRect(originX: 0, originY: 0, width: viewWidth, height: viewHeight)
        }
        let viewAspect = viewWidth / viewHeight
        let videoAspect = videoWidth / videoHeight
        if videoAspect > viewAspect {
            let drawH = viewWidth / videoAspect
            return FittedViewportRect(originX: 0, originY: (viewHeight - drawH) * 0.5, width: viewWidth, height: drawH)
        }
        let drawW = viewHeight * videoAspect
        return FittedViewportRect(originX: (viewWidth - drawW) * 0.5, originY: 0, width: drawW, height: viewHeight)
    }

    private mutating func clampPanInPlace() {
        let maxPan = max(0.0, zoom - 1.0)
        panX = min(max(panX, -maxPan), maxPan)
        panY = min(max(panY, -maxPan), maxPan)
    }

    private static func clampZoom(_ value: Double) -> Double {
        guard value.isFinite else { return minZoom }
        return min(max(value, minZoom), maxZoom)
    }
}
