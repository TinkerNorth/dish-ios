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
        stroke: DishTheme.primary,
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

extension View {
    /// Lays a touch surface in `shape` over this view and reports its
    /// fingers on every landing, move and lift. Pass `ringStyle` to draw
    /// 120 Hz touch indicator rings directly via `CAShapeLayer` with zero
    /// SwiftUI view diffs.
    func onFingers(
        _ shape: some Shape,
        ringStyle: FingerRingStyle? = nil,
        _ onChange: @escaping @MainActor (FingerChange) -> Void
    ) -> some View {
        overlay(FingerSurface(shape: shape, ringStyle: ringStyle, onChange: onChange))
    }
}

/// A control's touch surface: a view of UIKit's own over the control, in
/// its shape, handed each finger the moment it lands and every finger at
/// once, where a SwiftUI gesture waits on arbitration and can lose a finger.
private struct FingerSurface<Hit: Shape>: UIViewRepresentable {
    let shape: Hit
    let ringStyle: FingerRingStyle?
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

/// The surface's view: the fingers on it in a ledger, reported on every
/// change; consumes `event?.coalescedTouches(for:)` for full 120–240 Hz
/// fidelity and updates `CAShapeLayer` touch rings with zero SwiftUI diffs.
private final class FingerSurfaceView: UIView {
    typealias Ledger = FingerLedger<ObjectIdentifier>

    var onChange: @MainActor (FingerChange) -> Void = { _ in }
    private var buildHitPath: ((CGRect) -> Path)?
    private var cachedHitPath: Path?
    private var cachedHitBounds: CGRect = .null
    private var hitPathDirty = true
    private var ledger = Ledger()
    private var orderedScratch: [UITouch] = []
    private var liftsScratch: [FingerLift] = []
    private var ringLayers: [CAShapeLayer] = []
    private var ringMaxCount = 0

    func setHitPath(_ builder: @escaping (CGRect) -> Path) {
        buildHitPath = builder
        hitPathDirty = true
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
        let circleRect = CGRect(x: -radius, y: -radius, width: diameter, height: diameter)
        let circlePath = CGPath(ellipseIn: circleRect, transform: nil)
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
        forEachInOrder(touches) { touch in
            ledger.landInPlace(ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp)
        }
        updateRingLayers()
        report(lifts: [])
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        var needsFinalReport = false
        forEachInOrder(touches) { touch in
            let key = ObjectIdentifier(touch)
            if let coalesced = event?.coalescedTouches(for: touch), coalesced.count > 1 {
                for sample in coalesced {
                    ledger.moveInPlace(key, to: sample.location(in: self))
                    report(lifts: [])
                }
                return
            }
            ledger.moveInPlace(key, to: touch.location(in: self))
            needsFinalReport = true
        }
        updateRingLayers()
        if needsFinalReport {
            report(lifts: [])
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        liftsScratch.removeAll(keepingCapacity: true)
        forEachInOrder(touches) { touch in
            if let lift = ledger.liftInPlace(ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp) {
                liftsScratch.append(lift)
            }
        }
        updateRingLayers()
        report(lifts: liftsScratch)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        forEachInOrder(touches) { touch in
            ledger.cancelInPlace(ObjectIdentifier(touch))
        }
        updateRingLayers()
        report(lifts: [])
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            ledger = Ledger()
            updateRingLayers()
        }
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

    private func report(lifts: [FingerLift]) {
        onChange(FingerChange(fingers: ledger.fingers, lifts: lifts, size: bounds.size))
    }
}
