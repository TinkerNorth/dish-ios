// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI
import UIKit

/// Style for zero-diff UIKit `CAShapeLayer` finger rings rendered directly
/// inside `FingerSurfaceView` without triggering 120 Hz SwiftUI body diffs.
struct FingerRingStyle: Equatable {
    let diameter: CGFloat
    let lineWidth: CGFloat
    let maxRings: Int
    let stroke: Color
    let fill: Color

    static let single = FingerRingStyle(
        diameter: DishSize.pointerRing,
        lineWidth: DishSize.padHeldStroke,
        maxRings: 1,
        stroke: DishTheme.touchCursorReticle,
        fill: DishTheme.padGlow
    )

    static let dual = FingerRingStyle(
        diameter: DishSize.pointerRing,
        lineWidth: DishSize.padHeldStroke,
        maxRings: 2,
        stroke: DishTheme.primary,
        fill: DishTheme.padGlow
    )
}

/// Callbacks for iPadOS pointer hover, trackpad two-finger scroll, and Apple Pencil squeeze/double-tap.
struct FingerAuxiliaryCallbacks {
    var onHover: (@MainActor (CGPoint, CGSize) -> Void)?
    var onScrollWheel: (@MainActor (CGFloat, CGFloat) -> Void)?
    var onPencilDoubleTap: (@MainActor () -> Void)?

    static let none = FingerAuxiliaryCallbacks()
}

extension View {
    /// Lays a touch surface in `shape` over this view and reports its fingers on
    /// every landing, move and lift. Pass `ringStyle` to draw 120 Hz touch
    /// indicator rings directly via `CAShapeLayer` with zero SwiftUI diffs.
    func onFingers(
        _ shape: some Shape,
        ringStyle: FingerRingStyle? = nil,
        auxiliary: FingerAuxiliaryCallbacks = .none,
        _ onChange: @escaping @MainActor (FingerChange) -> Void
    ) -> some View {
        overlay(FingerSurface(shape: shape, ringStyle: ringStyle, auxiliary: auxiliary, onChange: onChange))
    }
}

private struct FingerSurface<Hit: Shape>: UIViewRepresentable {
    let shape: Hit
    let ringStyle: FingerRingStyle?
    let auxiliary: FingerAuxiliaryCallbacks
    let onChange: @MainActor (FingerChange) -> Void

    func makeUIView(context: Context) -> FingerSurfaceView {
        let view = FingerSurfaceView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        view.setHitPath { shape.path(in: $0) }
        return view
    }

    func updateUIView(_ view: FingerSurfaceView, context: Context) {
        view.onChange = onChange
        view.configureAuxiliary(auxiliary)
        if let ringStyle {
            let strokeColor = ringStyle.stroke.resolve(in: context.environment).cgColor
            let fillColor = ringStyle.fill.resolve(in: context.environment).cgColor
            view.configureRings(
                maxRings: ringStyle.maxRings,
                diameter: ringStyle.diameter,
                lineWidth: ringStyle.lineWidth,
                stroke: strokeColor,
                fill: fillColor
            )
        } else {
            view.disableRings()
        }
    }
}

/// Multi-touch UIKit surface consuming `event?.coalescedTouches(for:)` (120–240 Hz),
/// Apple Pencil tilt/pressure/double-tap, iPadOS pointer hover & scroll-wheel gestures,
/// and zero-diff `CAShapeLayer` touch rings.
private final class FingerSurfaceView: UIView, UIPencilInteractionDelegate {
    typealias Ledger = FingerLedger<ObjectIdentifier>

    var onChange: @MainActor (FingerChange) -> Void = { _ in }
    private var auxiliary = FingerAuxiliaryCallbacks.none
    private var hoverRecognizer: UIHoverGestureRecognizer?
    private var scrollRecognizer: UIPanGestureRecognizer?
    private var pencilInteraction: UIPencilInteraction?
    private var buildHitPath: ((CGRect) -> Path)?
    private var cachedHitPath: Path?
    private var cachedHitBounds: CGRect = .null
    private var hitPathDirty = true
    private var ledger = Ledger()
    private var lastTouchTimestamp: TimeInterval = 0
    private var orderedScratch: [UITouch] = []
    private var liftsScratch: [FingerLift] = []
    private var ringLayers: [CAShapeLayer] = []
    private var ringMaxCount = 0

    func setHitPath(_ builder: @escaping (CGRect) -> Path) {
        buildHitPath = builder
        hitPathDirty = true
    }

    func configureAuxiliary(_ callbacks: FingerAuxiliaryCallbacks) {
        auxiliary = callbacks
        if callbacks.onHover != nil, hoverRecognizer == nil {
            let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
            addGestureRecognizer(hover)
            hoverRecognizer = hover
        }
        if callbacks.onScrollWheel != nil, scrollRecognizer == nil {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleScrollPan(_:)))
            pan.allowedScrollTypesMask = .all
            pan.allowedTouchTypes = []
            addGestureRecognizer(pan)
            scrollRecognizer = pan
        }
        if callbacks.onPencilDoubleTap != nil, pencilInteraction == nil {
            let interaction = UIPencilInteraction()
            interaction.delegate = self
            addInteraction(interaction)
            pencilInteraction = interaction
        }
    }

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        auxiliary.onHover?(recognizer.location(in: self), bounds.size)
    }

    @objc private func handleScrollPan(_ recognizer: UIPanGestureRecognizer) {
        guard recognizer.state == .changed else { return }
        let delta = recognizer.translation(in: self)
        recognizer.setTranslation(.zero, in: self)
        if delta.x != 0 || delta.y != 0 {
            auxiliary.onScrollWheel?(delta.x, delta.y)
        }
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        auxiliary.onPencilDoubleTap?()
    }

    func configureRings(
        maxRings: Int,
        diameter: CGFloat,
        lineWidth: CGFloat,
        stroke: CGColor,
        fill: CGColor
    ) {
        ringMaxCount = max(maxRings, 0)
        let radius = diameter * 0.5
        let circlePath = CGPath(ellipseIn: CGRect(x: -radius, y: -radius, width: diameter, height: diameter), transform: nil)
        while ringLayers.count < ringMaxCount {
            let ring = CAShapeLayer()
            ring.isHidden = true
            layer.addSublayer(ring)
            ringLayers.append(ring)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (idx, ring) in ringLayers.enumerated() {
            ring.path = circlePath
            ring.lineWidth = lineWidth
            ring.strokeColor = stroke
            ring.fillColor = fill
            if idx >= ringMaxCount {
                ring.isHidden = true
            }
        }
        CATransaction.commit()
    }

    func disableRings() {
        guard ringMaxCount > 0 else { return }
        ringMaxCount = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for ring in ringLayers {
            ring.isHidden = true
        }
        CATransaction.commit()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let buildHitPath else { return true }
        if hitPathDirty || cachedHitBounds != bounds {
            cachedHitPath = buildHitPath(bounds)
            cachedHitBounds = bounds
            hitPathDirty = false
        }
        return cachedHitPath?.contains(point) ?? true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        var timestamp = lastTouchTimestamp
        forEachInOrder(touches) { touch in
            timestamp = touch.timestamp
            ledger.landInPlace(ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp, meta: sampleMeta(touch))
        }
        lastTouchTimestamp = timestamp
        updateRingLayers()
        report(lifts: [], timestamp: timestamp)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        var needsFinalReport = false
        var timestamp = lastTouchTimestamp
        forEachInOrder(touches) { touch in
            let key = ObjectIdentifier(touch)
            if let coalesced = event?.coalescedTouches(for: touch), coalesced.count > 1 {
                for sample in coalesced {
                    timestamp = sample.timestamp
                    lastTouchTimestamp = timestamp
                    ledger.moveInPlace(key, to: sample.location(in: self), meta: sampleMeta(sample))
                    report(lifts: [], timestamp: timestamp)
                }
                return
            }
            timestamp = touch.timestamp
            ledger.moveInPlace(key, to: touch.location(in: self), meta: sampleMeta(touch))
            needsFinalReport = true
        }
        lastTouchTimestamp = timestamp
        updateRingLayers()
        if needsFinalReport {
            report(lifts: [], timestamp: timestamp)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        var timestamp = lastTouchTimestamp
        liftsScratch.removeAll(keepingCapacity: true)
        forEachInOrder(touches) { touch in
            timestamp = touch.timestamp
            if let lift = ledger.liftInPlace(ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp) {
                liftsScratch.append(lift)
            }
        }
        lastTouchTimestamp = timestamp
        updateRingLayers()
        report(lifts: liftsScratch, timestamp: timestamp)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        var timestamp = lastTouchTimestamp
        forEachInOrder(touches) { touch in
            timestamp = touch.timestamp
            ledger.cancelInPlace(ObjectIdentifier(touch))
        }
        lastTouchTimestamp = timestamp
        updateRingLayers()
        report(lifts: [], timestamp: timestamp)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            ledger = Ledger()
            updateRingLayers()
        }
    }

    private func sampleMeta(_ touch: UITouch) -> FingerSampleMeta {
        let isPencil = touch.type == .pencil
        return FingerSampleMeta(
            isPencil: isPencil,
            force: touch.force,
            maxForce: touch.maximumPossibleForce,
            altitudeAngle: isPencil ? touch.altitudeAngle : 0,
            azimuthAngle: isPencil ? touch.azimuthAngle(in: self) : 0,
            majorRadius: touch.majorRadius
        )
    }

    private func updateRingLayers() {
        guard ringMaxCount > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let fingers = ledger.fingers
        for idx in 0 ..< ringLayers.count {
            let ring = ringLayers[idx]
            if idx < ringMaxCount, idx < fingers.count {
                ring.position = fingers[idx].location
                ring.isHidden = false
            } else {
                ring.isHidden = true
            }
        }
        CATransaction.commit()
    }

    private func forEachInOrder(_ touches: Set<UITouch>, _ body: (UITouch) -> Void) {
        if touches.count <= 1 {
            if let only = touches.first {
                body(only)
            }
            return
        }
        orderedScratch.removeAll(keepingCapacity: true)
        defer { orderedScratch.removeAll(keepingCapacity: true) }
        orderedScratch.append(contentsOf: touches)
        orderedScratch.sort { $0.timestamp < $1.timestamp }
        for touch in orderedScratch {
            body(touch)
        }
    }

    private func report(lifts: [FingerLift], timestamp: TimeInterval) {
        onChange(FingerChange(fingers: ledger.fingers, lifts: lifts, size: bounds.size, timestamp: timestamp))
    }
}
