// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTokens
import SwiftUI

/// Responsive geometry for `MouseCover` (D-80): side-by-side proportional column
/// in wide landscape, stacked below `MovePad` in portrait or narrow split view.
enum MouseSurfaceLayout: Equatable {
    case sideBySide(columnWidth: CGFloat)
    case stacked(buttonHeight: CGFloat)
}

/// The gamepad's scaled measures derived from `PadLayoutMath` (D-80).
struct PadMetrics: Equatable {
    let stick: CGFloat
    let stickThumb: CGFloat
    let clickStick: CGFloat
    let clickStickThumb: CGFloat
    let face: CGFloat
    let faceOverlap: CGFloat
    let dpadKey: CGFloat
    let rail: CGFloat
    let trackpad: CGSize
    let roundButton: CGFloat
    let shoulderWidth: CGFloat
    let shoulderHeight: CGFloat
    let lightbarWidth: CGFloat
    let lightbarHeight: CGFloat
    let micMuteSize: CGFloat
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let outerGap: CGFloat
    let clusterGap: CGFloat
    let columnGap: CGFloat
    let rowGap: CGFloat
    let dpadIndent: CGFloat

    init(
        stick: CGFloat,
        stickThumb: CGFloat,
        clickStick: CGFloat,
        clickStickThumb: CGFloat,
        face: CGFloat,
        faceOverlap: CGFloat = DishSharedUI.DishSpace.s4,
        dpadKey: CGFloat,
        rail: CGFloat,
        trackpad: CGSize,
        roundButton: CGFloat = DishSize.padRound,
        shoulderWidth: CGFloat = DishSize.padShoulderWidth,
        shoulderHeight: CGFloat = DishSize.padShoulderHeight,
        lightbarWidth: CGFloat = DishSize.lightbarWidth,
        lightbarHeight: CGFloat = DishSize.lightbarHeight,
        micMuteSize: CGFloat = DishSize.micMuteSize,
        horizontalPadding: CGFloat = DishSharedUI.DishSpace.s6,
        verticalPadding: CGFloat = DishSharedUI.DishSpace.s4,
        outerGap: CGFloat = DishSharedUI.DishSpace.s6,
        clusterGap: CGFloat = DishSharedUI.DishSpace.s4,
        columnGap: CGFloat = DishSharedUI.DishSpace.s4,
        rowGap: CGFloat = DishSharedUI.DishSpace.s4,
        dpadIndent: CGFloat = 37
    ) {
        self.stick = stick
        self.stickThumb = stickThumb
        self.clickStick = clickStick
        self.clickStickThumb = clickStickThumb
        self.face = face
        self.faceOverlap = faceOverlap
        self.dpadKey = dpadKey
        self.rail = rail
        self.trackpad = trackpad
        self.roundButton = roundButton
        self.shoulderWidth = shoulderWidth
        self.shoulderHeight = shoulderHeight
        self.lightbarWidth = lightbarWidth
        self.lightbarHeight = lightbarHeight
        self.micMuteSize = micMuteSize
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.outerGap = outerGap
        self.clusterGap = clusterGap
        self.columnGap = columnGap
        self.rowGap = rowGap
        self.dpadIndent = dpadIndent
    }

    init(spec: PadLayoutSpec) {
        self.init(
            stick: CGFloat(spec.stick),
            stickThumb: CGFloat(spec.stickThumb),
            clickStick: CGFloat(spec.clickStick),
            clickStickThumb: CGFloat(spec.clickStickThumb),
            face: CGFloat(spec.face),
            faceOverlap: CGFloat(spec.faceOverlap),
            dpadKey: CGFloat(spec.dpadKey),
            rail: CGFloat(spec.rail),
            trackpad: CGSize(width: CGFloat(spec.trackpadWidth), height: CGFloat(spec.trackpadHeight)),
            roundButton: CGFloat(spec.roundButton),
            shoulderWidth: CGFloat(spec.shoulderWidth),
            shoulderHeight: CGFloat(spec.shoulderHeight),
            lightbarWidth: CGFloat(spec.lightbarWidth),
            lightbarHeight: CGFloat(spec.lightbarHeight),
            micMuteSize: CGFloat(spec.micMuteSize),
            horizontalPadding: CGFloat(spec.horizontalPadding),
            verticalPadding: CGFloat(spec.verticalPadding),
            outerGap: CGFloat(spec.outerGap),
            clusterGap: CGFloat(spec.clusterGap),
            columnGap: CGFloat(spec.columnGap),
            rowGap: CGFloat(spec.rowGap),
            dpadIndent: CGFloat(spec.dpadIndent)
        )
    }

    /// The touchpad's two click zones: half a stick tall.
    var clickZone: CGFloat {
        stick / 2
    }

    /// The phone's base preset, from the boards.
    static let compact = PadMetrics(
        stick: DishSize.padStick,
        stickThumb: DishSize.padStickThumb,
        clickStick: DishSize.padClickStick,
        clickStickThumb: DishSize.padClickStickThumb,
        face: DishSize.padFace,
        faceOverlap: DishSharedUI.DishSpace.s4,
        dpadKey: DishSize.padDpadKey,
        rail: DishSize.padRail,
        trackpad: CGSize(width: DishSize.padTrackpadWidth, height: DishSize.padTrackpadHeight)
    )

    /// An iPad's landscape base preset.
    static let regular = PadMetrics(
        stick: DishSize.padStickRegular,
        stickThumb: DishSize.padStickThumbRegular,
        clickStick: DishSize.padClickStickRegular,
        clickStickThumb: DishSize.padClickStickThumbRegular,
        face: DishSize.padFaceRegular,
        faceOverlap: DishSharedUI.DishSpace.s6,
        dpadKey: DishSize.padDpadKeyRegular,
        rail: DishSize.padRailRegular,
        trackpad: CGSize(width: DishSize.padTrackpadWidthRegular, height: DishSize.padTrackpadHeightRegular),
        horizontalPadding: DishSharedUI.DishSpace.s8,
        verticalPadding: DishSharedUI.DishSpace.s6,
        outerGap: DishSharedUI.DishSpace.s8,
        clusterGap: DishSharedUI.DishSpace.s6,
        columnGap: DishSharedUI.DishSpace.s6,
        rowGap: DishSharedUI.DishSpace.s6,
        dpadIndent: 64
    )
}

/// How the gamepad stands in its play surface: posture, scaled metrics, and
/// optional bottom-anchored tablet band height.
struct PadLayout: Equatable {
    let mode: PadLayoutMode
    let metrics: PadMetrics
    /// The band's height on tall upright tablets; nil fills the play area.
    let band: CGFloat?
    let requiredSize: CGSize

    init(
        mode: PadLayoutMode = .landscape,
        metrics: PadMetrics,
        band: CGFloat?,
        requiredSize: CGSize = .zero
    ) {
        self.mode = mode
        self.metrics = metrics
        self.band = band
        self.requiredSize = requiredSize
    }
}

/// Computes the responsive zero-overflow `PadLayout` for the measured inner play
/// bounds (falling back to `window.size` before first geometry pass).
func padLayout(
    _ window: WindowFacts,
    playSize: CGSize? = nil,
    features: PadSkinFeatures = .xbox
) -> PadLayout {
    let size = effectivePlaySize(playSize, fallback: window)
    let spec = PadLayoutMath.compute(
        width: Double(size.width),
        height: Double(size.height),
        features: features,
        uprightBandHeight: Double(DishSize.padUprightHeight)
    )
    return PadLayout(
        mode: spec.mode,
        metrics: PadMetrics(spec: spec),
        band: spec.bandHeight.map { CGFloat($0) },
        requiredSize: CGSize(width: CGFloat(spec.requiredWidth), height: CGFloat(spec.requiredHeight))
    )
}

func effectivePlaySize(_ playSize: CGSize?, fallback window: WindowFacts) -> CGSize {
    if let playSize, playSize.width > 1, playSize.height > 1 {
        return playSize
    }
    return window.size
}

/// D-80 responsive layout for `MouseCover`: stacked on portrait or `< 480 pt`
/// Split View, side-by-side with proportional `min(180, width * 0.34)` column
/// on landscape viewports.
func mouseSurfaceLayout(for size: CGSize) -> MouseSurfaceLayout {
    if size.width < size.height || size.width < DishLayout.windowHeightCompact {
        let height = max(72, min(110, floor(size.height * 0.22)))
        return .stacked(buttonHeight: height)
    }
    return .sideBySide(columnWidth: min(DishSize.mouseColumn, floor(size.width * 0.34)))
}

/// Selects the session matching `play.targetConnectionId` when multiple PCs are
/// streaming simultaneously, falling back to the primary session.
func playTargetSession(play: PlayFacts?, sessions: [SessionFact]) -> SessionFact? {
    if let targetId = play?.targetConnectionId,
       let matched = sessions.first(where: { $0.id == targetId })
    {
        return matched
    }
    return sessions.first
}

/// Computes the visual cluster offset, mirroring `offsetX` on right-side
/// symmetric pairs (triggers, shoulders).
func clusterOffset(_ layout: PadClusterLayout, mirrorX: Bool = false) -> CGSize {
    CGSize(width: CGFloat(mirrorX ? -layout.offsetX : layout.offsetX), height: CGFloat(layout.offsetY))
}

/// Pure baseline + touch-delta offset for PadArrange dragging (eliminates
/// frame-over-frame quadratic runaway).
func arrangedDragOffset(baselineX: Double, baselineY: Double, deltaX: Double, deltaY: Double) -> (x: Double, y: Double) {
    (
        x: max(-PadClusterLayout.maxOffset, min(PadClusterLayout.maxOffset, baselineX + deltaX)),
        y: max(-PadClusterLayout.maxOffset, min(PadClusterLayout.maxOffset, baselineY + deltaY))
    )
}

/// Active single-finger drag baseline recorded at touch-down in `PadArrangeView`.
struct PadDragSession: Equatable {
    let cluster: PadCluster
    let fingerId: Int
    let baselineOffsetX: Double
    let baselineOffsetY: Double
}

/// Local in-flight drag/slider draft for `PadArrangeView` so 120 Hz gesture
/// updates stay purely in local `@State` and only persist to `PadArrangeStore`
/// (`JSONEncoder` + `UserDefaults`) when the drag or slider finishes.
struct PadArrangeDraft: Equatable {
    private(set) var session: PadDragSession?
    private(set) var cluster: PadCluster?
    private(set) var layout: PadClusterLayout?

    func displayedLayout(for target: PadCluster, committed: PadClusterLayout) -> PadClusterLayout {
        guard cluster == target, let layout else { return committed }
        return layout
    }

    /// Applies one finger change during a cluster drag; returns a layout to
    /// persist only once the finger lifts with a changed offset.
    mutating func handleDrag(
        cluster target: PadCluster,
        lead: Finger?,
        committed: PadClusterLayout
    ) -> (cluster: PadCluster, layout: PadClusterLayout)? {
        guard let finger = lead else {
            guard session?.cluster == target else { return nil }
            session = nil
            return commit()
        }
        let current = displayedLayout(for: target, committed: committed)
        let active: PadDragSession = if let existing = session, existing.cluster == target, existing.fingerId == finger.id {
            existing
        } else {
            PadDragSession(
                cluster: target,
                fingerId: finger.id,
                baselineOffsetX: current.offsetX,
                baselineOffsetY: current.offsetY
            )
        }
        session = active
        let next = arrangedDragOffset(
            baselineX: active.baselineOffsetX,
            baselineY: active.baselineOffsetY,
            deltaX: Double(finger.location.x - finger.origin.x),
            deltaY: Double(finger.location.y - finger.origin.y)
        )
        cluster = target
        layout = PadClusterLayout(offsetX: next.x, offsetY: next.y, scale: current.scale, visible: current.visible)
        return nil
    }

    mutating func updateScale(cluster target: PadCluster, scale: Double, committed: PadClusterLayout) {
        let current = displayedLayout(for: target, committed: committed)
        cluster = target
        layout = PadClusterLayout(offsetX: current.offsetX, offsetY: current.offsetY, scale: scale, visible: current.visible)
    }

    mutating func commit() -> (cluster: PadCluster, layout: PadClusterLayout)? {
        defer { clear() }
        guard let cluster, let layout else { return nil }
        return (cluster, layout)
    }

    mutating func clear() {
        session = nil
        cluster = nil
        layout = nil
    }
}

/// Computes the clamped canvas position and live visual drag offset for a chip
/// in `PadArrangeView`, anchoring the `.onFingers` surface at the touch-began
/// baseline while dragging so touch deltas never oscillate or compound.
func arrangeChipPlacement(
    cluster: PadCluster,
    layout: PadClusterLayout,
    origin: CGPoint,
    canvas: CGSize,
    drag: PadDragSession?
) -> (anchor: CGPoint, liveOffset: CGSize) {
    let dragging = drag?.cluster == cluster
    let anchorX = dragging ? (drag?.baselineOffsetX ?? layout.offsetX) : layout.offsetX
    let anchorY = dragging ? (drag?.baselineOffsetY ?? layout.offsetY) : layout.offsetY
    let clampedAnchor = CGPoint(
        x: min(max(origin.x + CGFloat(anchorX), 44), max(44, canvas.width - 44)),
        y: min(max(origin.y + CGFloat(anchorY), 28), max(28, canvas.height - 28))
    )
    guard dragging else { return (clampedAnchor, .zero) }
    let targetX = min(max(origin.x + CGFloat(layout.offsetX), 44), max(44, canvas.width - 44))
    let targetY = min(max(origin.y + CGFloat(layout.offsetY), 28), max(28, canvas.height - 28))
    return (clampedAnchor, CGSize(width: targetX - clampedAnchor.x, height: targetY - clampedAnchor.y))
}

/// Default resting chip coordinates inside `PadArrangeView` for each orientation.
func arrangeDefaultPosition(for cluster: PadCluster, in size: CGSize, orientation: PadArrangeOrientation) -> CGPoint {
    switch orientation {
    case .landscape:
        landscapeArrangePosition(for: cluster, in: size)
    case .upright:
        uprightArrangePosition(for: cluster, in: size)
    }
}

private func landscapeArrangePosition(for cluster: PadCluster, in size: CGSize) -> CGPoint {
    switch cluster {
    case .triggers: CGPoint(x: size.width * 0.5, y: size.height * 0.14)
    case .shoulders: CGPoint(x: size.width * 0.5, y: size.height * 0.28)
    case .leftStick: CGPoint(x: size.width * 0.18, y: size.height * 0.48)
    case .leftClickStick: CGPoint(x: size.width * 0.32, y: size.height * 0.48)
    case .dpad: CGPoint(x: size.width * 0.24, y: size.height * 0.78)
    case .trackpad: CGPoint(x: size.width * 0.5, y: size.height * 0.45)
    case .centerButtons: CGPoint(x: size.width * 0.5, y: size.height * 0.72)
    case .faceButtons: CGPoint(x: size.width * 0.82, y: size.height * 0.48)
    case .rightClickStick: CGPoint(x: size.width * 0.68, y: size.height * 0.78)
    case .rightStick: CGPoint(x: size.width * 0.82, y: size.height * 0.78)
    }
}

private func uprightArrangePosition(for cluster: PadCluster, in size: CGSize) -> CGPoint {
    switch cluster {
    case .triggers: CGPoint(x: size.width * 0.24, y: size.height * 0.12)
    case .shoulders: CGPoint(x: size.width * 0.76, y: size.height * 0.12)
    case .trackpad: CGPoint(x: size.width * 0.5, y: size.height * 0.28)
    case .dpad: CGPoint(x: size.width * 0.24, y: size.height * 0.50)
    case .faceButtons: CGPoint(x: size.width * 0.76, y: size.height * 0.50)
    case .leftStick: CGPoint(x: size.width * 0.16, y: size.height * 0.72)
    case .leftClickStick: CGPoint(x: size.width * 0.38, y: size.height * 0.72)
    case .rightClickStick: CGPoint(x: size.width * 0.62, y: size.height * 0.72)
    case .rightStick: CGPoint(x: size.width * 0.84, y: size.height * 0.72)
    case .centerButtons: CGPoint(x: size.width * 0.5, y: size.height * 0.90)
    }
}
