// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if !os(tvOS)
import QuartzCore
import SwiftUI
import UIKit

/// Zero-diff `CAShapeLayer` floating/fixed thumbstick touch surface (`D-108`).
/// Eliminates 120 Hz SwiftUI `@State var touch` invalidations inside `PadStickControl`.
package struct FloatingStickSurface: UIViewRepresentable {
    let baseDiameter: CGFloat
    let thumbDiameter: CGFloat
    let floating: Bool
    let overlay: Bool
    let hapticsEnabled: Bool
    let onMove: @MainActor (CGVector?) -> Void

    package init(
        baseDiameter: CGFloat,
        thumbDiameter: CGFloat,
        floating: Bool,
        overlay: Bool,
        hapticsEnabled: Bool,
        onMove: @escaping @MainActor (CGVector?) -> Void
    ) {
        self.baseDiameter = baseDiameter
        self.thumbDiameter = thumbDiameter
        self.floating = floating
        self.overlay = overlay
        self.hapticsEnabled = hapticsEnabled
        self.onMove = onMove
    }

    package func makeUIView(context: Context) -> FloatingStickSurfaceView {
        let view = FloatingStickSurfaceView()
        view.isMultipleTouchEnabled = false
        view.backgroundColor = .clear
        return view
    }

    package func updateUIView(_ view: FloatingStickSurfaceView, context: Context) {
        let env = context.environment
        let palette = StickLayerColors(
            baseFill: (overlay ? DishTheme.padOverlayFill : DishTheme.surface).resolve(in: env).cgColor,
            baseStroke: (overlay ? DishTheme.padOverlayStroke : DishTheme.outline).resolve(in: env).cgColor,
            haloStroke: DishTheme.padOverlayHalo.resolve(in: env).cgColor,
            thumbFill: (overlay ? DishTheme.padOverlayActiveFill : DishTheme.padThumb).resolve(in: env).cgColor,
            thumbStrokeIdle: (overlay ? DishTheme.padOverlayStroke : DishTheme.outline).resolve(in: env).cgColor,
            thumbStrokeActive: DishTheme.primary.resolve(in: env).cgColor,
            glowFill: DishTheme.padGlow.resolve(in: env).cgColor
        )
        view.configure(
            baseDiameter: baseDiameter,
            thumbDiameter: thumbDiameter,
            floating: floating,
            overlay: overlay,
            hapticsEnabled: hapticsEnabled,
            colors: palette,
            onMove: onMove
        )
    }
}

private struct StickLayerColors {
    let baseFill: CGColor
    let baseStroke: CGColor
    let haloStroke: CGColor
    let thumbFill: CGColor
    let thumbStrokeIdle: CGColor
    let thumbStrokeActive: CGColor
    let glowFill: CGColor
}

package final class FloatingStickSurfaceView: UIView {
    private let haloLayer = CAShapeLayer()
    private let baseLayer = CAShapeLayer()
    private let glowLayer = CAShapeLayer()
    private let thumbLayer = CAShapeLayer()

    private var baseDiameter: CGFloat = DishSize.padStick
    private var thumbDiameter: CGFloat = DishSize.padStickThumb
    private var floating = false
    private var overlay = false
    private var hapticsEnabled = false
    private var colors: StickLayerColors?
    private var onMove: @MainActor (CGVector?) -> Void = { _ in }

    private var activeTouch: UITouch?
    private var anchorCenter = CGPoint.zero
    private var atRim = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.addSublayer(haloLayer)
        layer.addSublayer(baseLayer)
        layer.addSublayer(glowLayer)
        layer.addSublayer(thumbLayer)
        glowLayer.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    fileprivate func configure(
        baseDiameter: CGFloat,
        thumbDiameter: CGFloat,
        floating: Bool,
        overlay: Bool,
        hapticsEnabled: Bool,
        colors: StickLayerColors,
        onMove: @escaping @MainActor (CGVector?) -> Void
    ) {
        self.baseDiameter = baseDiameter
        self.thumbDiameter = thumbDiameter
        self.floating = floating
        self.overlay = overlay
        self.hapticsEnabled = hapticsEnabled
        self.colors = colors
        self.onMove = onMove
        applyGeometry(active: activeTouch != nil, thumbPos: nil)
    }

    override package func layoutSubviews() {
        super.layoutSubviews()
        if activeTouch == nil {
            anchorCenter = CGPoint(x: bounds.midX, y: bounds.midY)
            applyGeometry(active: false, thumbPos: nil)
        }
    }

    override package func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        atRim = false
        let pt = touch.location(in: self)
        if floating {
            anchorCenter = pt
            applyGeometry(active: true, thumbPos: pt)
            onMove(.zero)
        } else {
            anchorCenter = CGPoint(x: bounds.midX, y: bounds.midY)
            stepStick(to: pt)
        }
    }

    override package func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch, touches.contains(activeTouch) else { return }
        if let coalesced = event?.coalescedTouches(for: activeTouch), coalesced.count > 1 {
            for sample in coalesced {
                stepStick(to: sample.location(in: self))
            }
            return
        }
        stepStick(to: activeTouch.location(in: self))
    }

    override package func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch, touches.contains(activeTouch) else { return }
        resetStick()
    }

    override package func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch, touches.contains(activeTouch) else { return }
        resetStick()
    }

    override package func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil, activeTouch != nil {
            resetStick()
        }
    }

    private func resetStick() {
        activeTouch = nil
        atRim = false
        anchorCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        applyGeometry(active: false, thumbPos: nil)
        onMove(nil)
    }

    private func stepStick(to point: CGPoint) {
        let radius = max(baseDiameter * 0.5, 1)
        var dx = point.x - anchorCenter.x
        var dy = point.y - anchorCenter.y
        var dist = hypot(dx, dy)
        if floating, dist > radius {
            let excess = dist - radius
            let minX = min(radius, bounds.width * 0.5)
            let maxX = max(minX, bounds.width - minX)
            let minY = min(radius, bounds.height * 0.5)
            let maxY = max(minY, bounds.height - minY)
            anchorCenter.x = min(max(anchorCenter.x + (dx / dist) * excess, minX), maxX)
            anchorCenter.y = min(max(anchorCenter.y + (dy / dist) * excess, minY), maxY)
            dx = point.x - anchorCenter.x
            dy = point.y - anchorCenter.y
            dist = hypot(dx, dy)
        }
        let travel = max(radius - thumbDiameter * 0.5, 1)
        let normMag = min(dist / radius, 1)
        let clampedThumb: CGPoint = if dist > 1e-4 {
            CGPoint(x: anchorCenter.x + (dx / dist) * (normMag * travel), y: anchorCenter.y + (dy / dist) * (normMag * travel))
        } else {
            anchorCenter
        }
        let hitRimNow = normMag >= 0.96
        if hitRimNow, !atRim, hapticsEnabled {
            PadHapticsEngine.shared.stickRim()
        }
        atRim = hitRimNow
        applyGeometry(active: true, thumbPos: clampedThumb)
        onMove(CGVector(dx: dx / radius, dy: dy / radius))
    }

    private func applyGeometry(active: Bool, thumbPos: CGPoint?) {
        guard let colors else { return }
        let baseR = baseDiameter * 0.5
        let thumbR = thumbDiameter * 0.5
        let glowD = thumbDiameter + DishSize.padGlow
        let center = active ? anchorCenter : CGPoint(x: bounds.midX, y: bounds.midY)
        let thumbCenter = thumbPos ?? center
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let basePath = CGPath(ellipseIn: CGRect(x: -baseR, y: -baseR, width: baseDiameter, height: baseDiameter), transform: nil)
        haloLayer.isHidden = !overlay
        haloLayer.path = basePath
        haloLayer.position = center
        haloLayer.fillColor = nil
        haloLayer.strokeColor = colors.haloStroke
        haloLayer.lineWidth = DishSize.padOverlayHaloStroke
        baseLayer.path = basePath
        baseLayer.position = center
        baseLayer.fillColor = colors.baseFill
        baseLayer.strokeColor = colors.baseStroke
        baseLayer.lineWidth = DishSize.padStroke
        glowLayer.path = CGPath(ellipseIn: CGRect(x: -glowD * 0.5, y: -glowD * 0.5, width: glowD, height: glowD), transform: nil)
        glowLayer.position = thumbCenter
        glowLayer.fillColor = colors.glowFill
        glowLayer.isHidden = !active
        thumbLayer.path = CGPath(ellipseIn: CGRect(x: -thumbR, y: -thumbR, width: thumbDiameter, height: thumbDiameter), transform: nil)
        thumbLayer.position = thumbCenter
        thumbLayer.fillColor = colors.thumbFill
        thumbLayer.strokeColor = active ? colors.thumbStrokeActive : colors.thumbStrokeIdle
        thumbLayer.lineWidth = DishSize.padHeldStroke
        CATransaction.commit()
    }
}
#endif
