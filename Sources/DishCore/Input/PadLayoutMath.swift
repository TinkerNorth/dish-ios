// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Adaptive layout posture for the on-screen gamepad (D-73, D-80).
public enum PadLayoutMode: String, CaseIterable, Equatable, Sendable {
    case landscape
    case upright

    /// Minimum width for landscape side-by-side gamepad layout; narrower or
    /// portrait viewports switch to the stacked upright layout.
    public static let uprightMaxWidth: Double = 560

    public static func resolve(width: Double, height: Double) -> PadLayoutMode {
        (width < height || width < uprightMaxWidth) ? .upright : .landscape
    }

    public var arrangeOrientation: PadArrangeOrientation {
        switch self {
        case .landscape: .landscape
        case .upright: .upright
        }
    }
}

/// Axis-aligned rectangle in points inside the gamepad's inner play bounds.
public struct PadRect: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double {
        x
    }

    public var maxX: Double {
        x + width
    }

    public var minY: Double {
        y
    }

    public var maxY: Double {
        y + height
    }

    /// Strict interior overlap check (touching edges do not count as overlap).
    public func intersects(_ other: PadRect, epsilon: Double = 0.001) -> Bool {
        minX + epsilon < other.maxX
            && other.minX + epsilon < maxX
            && minY + epsilon < other.maxY
            && other.minY + epsilon < maxY
    }

    public func isInside(width boundsWidth: Double, height boundsHeight: Double, epsilon: Double = 0.001) -> Bool {
        minX >= -epsilon
            && minY >= -epsilon
            && maxX <= boundsWidth + epsilon
            && maxY <= boundsHeight + epsilon
    }
}

/// Named control frame returned by `PadLayoutMath.resolveFrames`.
public struct PadControlFrame: Equatable, Sendable {
    public let name: String
    public let rect: PadRect

    public init(name: String, rect: PadRect) {
        self.name = name
        self.rect = rect
    }
}

/// Optional skin features that affect gamepad geometry.
public struct PadSkinFeatures: Equatable, Sendable {
    public let hasTrackpad: Bool
    public let hasLightbar: Bool
    public let hasMicMute: Bool

    public init(hasTrackpad: Bool = false, hasLightbar: Bool = false, hasMicMute: Bool = false) {
        self.hasTrackpad = hasTrackpad
        self.hasLightbar = hasLightbar
        self.hasMicMute = hasMicMute
    }

    public static let xbox = PadSkinFeatures()
    public static let dualSense = PadSkinFeatures(hasTrackpad: true, hasLightbar: true, hasMicMute: true)
}

/// Fully scaled, zero-overflow gamepad layout specification for a viewport.
public struct PadLayoutSpec: Equatable, Sendable {
    public let mode: PadLayoutMode
    public let bandHeight: Double?
    public let scale: Double
    public let stick: Double
    public let stickThumb: Double
    public let clickStick: Double
    public let clickStickThumb: Double
    public let face: Double
    public let faceOverlap: Double
    public let dpadKey: Double
    public let rail: Double
    public let trackpadWidth: Double
    public let trackpadHeight: Double
    public let roundButton: Double
    public let shoulderWidth: Double
    public let shoulderHeight: Double
    public let lightbarWidth: Double
    public let lightbarHeight: Double
    public let micMuteSize: Double
    public let horizontalPadding: Double
    public let verticalPadding: Double
    public let outerGap: Double
    public let clusterGap: Double
    public let columnGap: Double
    public let rowGap: Double
    public let dpadIndent: Double
    public let minPillWidth: Double
    public let requiredWidth: Double
    public let requiredHeight: Double

    public var dpadSide: Double {
        dpadKey * 3
    }

    public var faceDiamondWidth: Double {
        face * 3
    }

    public var faceDiamondHeight: Double {
        face * 3 - faceOverlap * 2
    }

    public var centerButtonsWidth: Double {
        roundButton * 3 + clusterGap * 2
    }
}

/// Pure deterministic 2D layout solver for the on-screen gamepad (D-80).
public enum PadLayoutMath {
    public static let tabletBandMinWidth: Double = 600
    public static let tabletBandMinHeight: Double = 900
    public static let tabletBandHeight: Double = 440
    public static let regularMinWidth: Double = 960
    public static let regularMinHeight: Double = 640

    private struct BasePreset {
        let stick: Double
        let stickThumb: Double
        let clickStick: Double
        let clickStickThumb: Double
        let face: Double
        let faceOverlap: Double
        let dpadKey: Double
        let rail: Double
        let trackpadWidth: Double
        let trackpadHeight: Double
        let roundButton: Double
        let shoulderWidth: Double
        let shoulderHeight: Double
        let lightbarWidth: Double
        let lightbarHeight: Double
        let micMuteSize: Double
        let horizontalPadding: Double
        let verticalPadding: Double
        let outerGap: Double
        let clusterGap: Double
        let columnGap: Double
        let rowGap: Double
        let minPillWidth: Double
    }

    private static let landscapeCompact = BasePreset(
        stick: 128,
        stickThumb: 60,
        clickStick: 90,
        clickStickThumb: 42,
        face: 52,
        faceOverlap: 8,
        dpadKey: 44,
        rail: 44,
        trackpadWidth: 200,
        trackpadHeight: 100,
        roundButton: 44,
        shoulderWidth: 112,
        shoulderHeight: 36,
        lightbarWidth: 80,
        lightbarHeight: 4,
        micMuteSize: 28,
        horizontalPadding: 12,
        verticalPadding: 8,
        outerGap: 12,
        clusterGap: 8,
        columnGap: 8,
        rowGap: 8,
        minPillWidth: 88
    )

    private static let landscapeRegular = BasePreset(
        stick: 200,
        stickThumb: 92,
        clickStick: 140,
        clickStickThumb: 64,
        face: 76,
        faceOverlap: 12,
        dpadKey: 64,
        rail: 64,
        trackpadWidth: 300,
        trackpadHeight: 150,
        roundButton: 44,
        shoulderWidth: 112,
        shoulderHeight: 36,
        lightbarWidth: 80,
        lightbarHeight: 4,
        micMuteSize: 28,
        horizontalPadding: 16,
        verticalPadding: 12,
        outerGap: 16,
        clusterGap: 12,
        columnGap: 12,
        rowGap: 12,
        minPillWidth: 120
    )

    private static let uprightCompact = BasePreset(
        stick: 128,
        stickThumb: 60,
        clickStick: 90,
        clickStickThumb: 42,
        face: 52,
        faceOverlap: 8,
        dpadKey: 44,
        rail: 72,
        trackpadWidth: 168,
        trackpadHeight: 84,
        roundButton: 44,
        shoulderWidth: 72,
        shoulderHeight: 36,
        lightbarWidth: 80,
        lightbarHeight: 4,
        micMuteSize: 28,
        horizontalPadding: 12,
        verticalPadding: 8,
        outerGap: 8,
        clusterGap: 6,
        columnGap: 12,
        rowGap: 8,
        minPillWidth: 88
    )

    /// Computes a zero-overflow `PadLayoutSpec` for the inner safe-area bounds.
    public static func compute(
        width: Double,
        height: Double,
        features: PadSkinFeatures = .xbox,
        uprightBandHeight: Double = tabletBandHeight
    ) -> PadLayoutSpec {
        let safeW = max(width, 1)
        let safeH = max(height, 1)
        let mode = PadLayoutMode.resolve(width: safeW, height: safeH)
        let band = bandHeight(mode: mode, width: safeW, height: safeH, uprightBandHeight: uprightBandHeight)
        let layoutH = band ?? safeH
        let base = preset(mode: mode, width: safeW, height: layoutH)
        let full = buildSpec(mode: mode, band: band, base: base, scale: 1.0, features: features)
        let rawScale = min(1.0, min(safeW / max(full.requiredWidth, 1), layoutH / max(full.requiredHeight, 1)))
        var spec = rawScale >= 0.999 ? full : buildSpec(mode: mode, band: band, base: base, scale: rawScale, features: features)
        if spec.requiredWidth > safeW || spec.requiredHeight > layoutH {
            let tightened = spec.scale * min(safeW / max(spec.requiredWidth, 1), layoutH / max(spec.requiredHeight, 1)) * 0.99
            spec = buildSpec(mode: mode, band: band, base: base, scale: tightened, features: features)
        }
        return spec
    }

    private static func bandHeight(mode: PadLayoutMode, width: Double, height: Double, uprightBandHeight: Double) -> Double? {
        guard mode == .upright, width >= tabletBandMinWidth, height >= tabletBandMinHeight else { return nil }
        return uprightBandHeight
    }

    private static func preset(mode: PadLayoutMode, width: Double, height: Double) -> BasePreset {
        switch mode {
        case .upright:
            uprightCompact
        case .landscape:
            (width >= regularMinWidth && height >= regularMinHeight) ? landscapeRegular : landscapeCompact
        }
    }

    private static func scaled(_ value: Double, by factor: Double, floorMin: Double = 1) -> Double {
        max(floorMin, floor(value * factor))
    }

    private static func buildSpec(
        mode: PadLayoutMode,
        band: Double?,
        base: BasePreset,
        scale: Double,
        features: PadSkinFeatures
    ) -> PadLayoutSpec {
        let stick = scaled(base.stick, by: scale)
        let clickStick = scaled(base.clickStick, by: scale)
        let dpadKey = scaled(base.dpadKey, by: scale)
        let clusterGap = scaled(base.clusterGap, by: scale, floorMin: 2)
        let dpadIndent = mode == .landscape ? max(0, floor((stick + clusterGap + clickStick - dpadKey * 3) * 0.4)) : 0
        let face = scaled(base.face, by: scale)
        let dims = ScaledDimensions(
            stick: stick,
            stickThumb: scaled(base.stickThumb, by: scale),
            clickStick: clickStick,
            clickStickThumb: scaled(base.clickStickThumb, by: scale),
            face: face,
            faceOverlap: min(floor(face * 0.25), scaled(base.faceOverlap, by: scale, floorMin: 0)),
            dpadKey: dpadKey,
            rail: scaled(base.rail, by: scale),
            trackpadWidth: scaled(base.trackpadWidth, by: scale),
            trackpadHeight: scaled(base.trackpadHeight, by: scale),
            roundButton: scaled(base.roundButton, by: scale),
            shoulderWidth: scaled(base.shoulderWidth, by: scale),
            shoulderHeight: scaled(base.shoulderHeight, by: scale),
            lightbarWidth: scaled(base.lightbarWidth, by: scale),
            lightbarHeight: max(2, floor(base.lightbarHeight * scale)),
            micMuteSize: scaled(base.micMuteSize, by: scale),
            horizontalPadding: scaled(base.horizontalPadding, by: scale, floorMin: 4),
            verticalPadding: scaled(base.verticalPadding, by: scale, floorMin: 4),
            outerGap: scaled(base.outerGap, by: scale, floorMin: 4),
            columnGap: scaled(base.columnGap, by: scale, floorMin: 4),
            rowGap: scaled(base.rowGap, by: scale, floorMin: 4),
            minPillWidth: scaled(base.minPillWidth, by: scale, floorMin: 48)
        )
        let req = requiredSize(mode: mode, dims: dims, dpadIndent: dpadIndent, clusterGap: clusterGap, features: features)
        return dims.toSpec(mode: mode, band: band, scale: scale, clusterGap: clusterGap, dpadIndent: dpadIndent, req: req)
    }
}

private struct ScaledDimensions {
    let stick: Double
    let stickThumb: Double
    let clickStick: Double
    let clickStickThumb: Double
    let face: Double
    let faceOverlap: Double
    let dpadKey: Double
    let rail: Double
    let trackpadWidth: Double
    let trackpadHeight: Double
    let roundButton: Double
    let shoulderWidth: Double
    let shoulderHeight: Double
    let lightbarWidth: Double
    let lightbarHeight: Double
    let micMuteSize: Double
    let horizontalPadding: Double
    let verticalPadding: Double
    let outerGap: Double
    let columnGap: Double
    let rowGap: Double
    let minPillWidth: Double

    func toSpec(
        mode: PadLayoutMode,
        band: Double?,
        scale: Double,
        clusterGap: Double,
        dpadIndent: Double,
        req: (width: Double, height: Double)
    ) -> PadLayoutSpec {
        PadLayoutSpec(
            mode: mode,
            bandHeight: band,
            scale: scale,
            stick: stick,
            stickThumb: stickThumb,
            clickStick: clickStick,
            clickStickThumb: clickStickThumb,
            face: face,
            faceOverlap: faceOverlap,
            dpadKey: dpadKey,
            rail: rail,
            trackpadWidth: trackpadWidth,
            trackpadHeight: trackpadHeight,
            roundButton: roundButton,
            shoulderWidth: shoulderWidth,
            shoulderHeight: shoulderHeight,
            lightbarWidth: lightbarWidth,
            lightbarHeight: lightbarHeight,
            micMuteSize: micMuteSize,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            outerGap: outerGap,
            clusterGap: clusterGap,
            columnGap: columnGap,
            rowGap: rowGap,
            dpadIndent: dpadIndent,
            minPillWidth: minPillWidth,
            requiredWidth: req.width,
            requiredHeight: req.height
        )
    }
}

private func requiredSize(
    mode: PadLayoutMode,
    dims: ScaledDimensions,
    dpadIndent: Double,
    clusterGap: Double,
    features: PadSkinFeatures
) -> (width: Double, height: Double) {
    switch mode {
    case .landscape:
        landscapeRequiredSize(dims: dims, dpadIndent: dpadIndent, clusterGap: clusterGap, features: features)
    case .upright:
        uprightRequiredSize(dims: dims, clusterGap: clusterGap, features: features)
    }
}

private func landscapeRequiredSize(
    dims: ScaledDimensions,
    dpadIndent: Double,
    clusterGap: Double,
    features: PadSkinFeatures
) -> (width: Double, height: Double) {
    let leftHandW = max(dims.stick + clusterGap + dims.clickStick, dpadIndent + dims.dpadKey * 3)
    let rightHandW = max(dims.face * 3, dims.clickStick + clusterGap + dims.stick)
    let centerButtonsW = dims.roundButton * 3 + clusterGap * 2
    let centreW = max(features.hasTrackpad ? dims.trackpadWidth : 0, centerButtonsW)
    let middleBodyW = leftHandW + dims.columnGap + centreW + dims.columnGap + rightHandW
    let middleTopW = dims.shoulderWidth * 2 + dims.roundButton * 2 + dims.minPillWidth + clusterGap * 4
    let reqW = dims.horizontalPadding * 2 + dims.rail * 2 + dims.outerGap * 2 + max(middleBodyW, middleTopW)

    let topBarH = max(dims.roundButton, dims.shoulderHeight)
    let leftH = dims.stick + dims.rowGap + dims.dpadKey * 3
    let rightH = (dims.face * 3 - dims.faceOverlap * 2) + dims.rowGap + dims.stick
    let centreItems: [Double] = [
        features.hasLightbar ? dims.lightbarHeight : nil,
        features.hasTrackpad ? dims.trackpadHeight : nil,
        features.hasMicMute ? dims.micMuteSize : nil,
        dims.roundButton
    ].compactMap(\.self)
    let centreH = centreItems.reduce(0, +) + Double(max(0, centreItems.count - 1)) * dims.rowGap
    let reqH = dims.verticalPadding * 2 + topBarH + dims.rowGap + max(leftH, max(rightH, centreH))
    return (reqW, reqH)
}

private func uprightRequiredSize(
    dims: ScaledDimensions,
    clusterGap: Double,
    features: PadSkinFeatures
) -> (width: Double, height: Double) {
    let row0W = dims.roundButton * 2 + dims.minPillWidth + clusterGap * 2
    let row1W = dims.rail * 2 + dims.shoulderWidth * 2 + clusterGap * 2 + dims.columnGap
    let row2 = uprightTrackpadRow(dims: dims, clusterGap: clusterGap, features: features)
    let row3W = dims.dpadKey * 3 + dims.columnGap + dims.face * 3
    let row4W = dims.stick * 2 + dims.clickStick * 2 + clusterGap * 2 + dims.columnGap
    let row5W = dims.roundButton * 3 + clusterGap * 2
    let maxRowW = max(max(row0W, row1W), max(max(row2.width, row3W), max(row4W, row5W)))
    let reqW = dims.horizontalPadding * 2 + maxRowW

    var rowHeights = [dims.roundButton, dims.shoulderHeight]
    if row2.height > 0 {
        rowHeights.append(row2.height)
    }
    rowHeights.append(max(dims.dpadKey * 3, dims.face * 3 - dims.faceOverlap * 2))
    rowHeights.append(dims.stick)
    rowHeights.append(dims.roundButton)
    let reqH = dims.verticalPadding * 2 + rowHeights.reduce(0, +) + Double(rowHeights.count - 1) * dims.rowGap
    return (reqW, reqH)
}

private func uprightTrackpadRow(
    dims: ScaledDimensions,
    clusterGap: Double,
    features: PadSkinFeatures
) -> (width: Double, height: Double) {
    guard features.hasTrackpad || features.hasLightbar || features.hasMicMute else { return (0, 0) }
    let mainW = features.hasTrackpad ? dims.trackpadWidth : (features.hasLightbar ? dims.lightbarWidth : 0)
    let width = mainW + (features.hasMicMute ? (mainW > 0 ? clusterGap : 0) + dims.micMuteSize : 0)
    let lightbarGap = (features.hasLightbar && features.hasTrackpad) ? max(2, floor(dims.rowGap * 0.5)) : 0
    let stackH = (features.hasLightbar ? dims.lightbarHeight : 0) + lightbarGap + (features.hasTrackpad ? dims.trackpadHeight : 0)
    return (width, max(stackH, features.hasMicMute ? dims.micMuteSize : 0))
}
