// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// A stick: a round base and a thumb that follows the finger to the rim,
/// backed by zero-diff `CAShapeLayer` rendering (`FloatingStickSurface`) so
/// 120 Hz stick motion triggers ZERO SwiftUI body invalidations (`D-108`).
struct PadStickControl: View {
    let base: CGFloat
    let thumb: CGFloat
    let label: String?
    var floating = false
    var overlay = false
    var hapticsEnabled = false
    let onMove: @MainActor (CGVector?) -> Void

    var body: some View {
        ZStack {
            FloatingStickSurface(
                baseDiameter: base,
                thumbDiameter: thumb,
                floating: floating,
                overlay: overlay,
                hapticsEnabled: hapticsEnabled,
                onMove: onMove
            )
            if let label {
                Text(label)
                    .font(DishFont.padSmall)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .foregroundStyle(DishTheme.muted)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: base, height: base)
    }
}

/// A trigger rail along a side (landscape) or horizontal pill (upright):
/// reports pull fraction in `0...1`, and nil on release.
struct TriggerRail: View {
    let title: String
    /// The rail's breadth (width).
    let breadth: CGFloat
    var horizontal = false
    var height: CGFloat?
    var overlay = false
    let onPull: (Double?) -> Void

    @State private var touch: CGPoint?

    private var baseFill: Color {
        overlay ? DishTheme.padOverlayFill : DishTheme.surface
    }

    private var activeFill: Color {
        overlay ? DishTheme.padOverlayActiveFill : DishTheme.primaryFill
    }

    private var idleStroke: Color {
        overlay ? DishTheme.padOverlayStroke : DishTheme.outline
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: horizontal ? .leading : .bottom) {
                Capsule().fill(baseFill)
                if horizontal {
                    Rectangle()
                        .fill(activeFill)
                        .frame(width: geometry.size.width * fillFraction(in: geometry.size))
                } else {
                    Rectangle()
                        .fill(activeFill)
                        .frame(height: geometry.size.height * fillFraction(in: geometry.size))
                }
                if overlay {
                    Capsule().stroke(DishTheme.padOverlayHalo, lineWidth: DishSize.padOverlayHaloStroke)
                }
                Capsule().stroke(touch == nil ? idleStroke : DishTheme.primary, lineWidth: DishSize.padStroke)
                railTitle
            }
            .clipShape(Capsule())
            .onFingers(Capsule()) { pull(leadFinger($0.fingers)?.location, in: $0.size) }
        }
        .frame(width: breadth, height: height)
    }

    @ViewBuilder private var railTitle: some View {
        if horizontal {
            Text(title)
                .font(DishFont.padLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(DishTheme.onSurface)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack {
                Text(title)
                    .font(DishFont.padLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(DishTheme.onSurface)
                    .padding(.top, DishSpace.s6)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func pullValue(_ location: CGPoint?, in size: CGSize) -> Double? {
        guard let location else { return nil }
        if horizontal {
            let fraction = Double(location.x / max(size.width, 1))
            return min(max(1 - fraction, 0), 1)
        }
        return Double(location.y / max(size.height, 1))
    }

    private func pull(_ location: CGPoint?, in size: CGSize) {
        guard location != touch else { return }
        touch = location
        onPull(pullValue(location, in: size))
    }

    private func fillFraction(in size: CGSize) -> CGFloat {
        guard let pulled = pullValue(touch, in: size) else { return 0 }
        return CGFloat(min(max(1 - pulled, 0), 1))
    }
}

/// The d-pad: a cross of four arms under one finger, which can slide from
/// arm to arm. It reports the finger's offset from the centre in arm
/// lengths, y down, and nil on release; the reducer reads the directions.
struct DirectionPad: View {
    /// One arm's side; the cross is three arms across.
    let key: CGFloat
    var overlay = false
    let onMove: (CGVector?) -> Void

    @State private var touch: CGPoint?

    private var idleFill: Color {
        overlay ? DishTheme.padOverlayFill : DishTheme.surfaceDim
    }

    private var activeFill: Color {
        overlay ? DishTheme.padOverlayActiveFill : DishTheme.primaryFill
    }

    private var idleStroke: Color {
        overlay ? DishTheme.padOverlayStroke : DishTheme.outline
    }

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                arm("chevron.up", lit: lit.up)
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
            GridRow {
                arm("chevron.left", lit: lit.left)
                Rectangle().fill(idleFill).frame(width: key, height: key)
                arm("chevron.right", lit: lit.right)
            }
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                arm("chevron.down", lit: lit.down)
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
        }
        .frame(width: side, height: side)
        .onFingers(Rectangle()) { follow(leadFinger($0.fingers)?.location) }
    }

    private var side: CGFloat {
        key * 3
    }

    private func follow(_ location: CGPoint?) {
        guard location != touch else { return }
        touch = location
        onMove(offset(of: location))
    }

    private func arm(_ symbol: String, lit: Bool) -> some View {
        Image(systemName: symbol)
            .font(DishFont.headline)
            .foregroundStyle(lit ? DishTheme.primary : DishTheme.muted)
            .frame(width: key, height: key)
            .background(RoundedRectangle(cornerRadius: DishSize.padCorner).fill(lit ? activeFill : idleFill))
            .overlay(RoundedRectangle(cornerRadius: DishSize.padCorner).stroke(
                lit ? DishTheme.primary : idleStroke,
                lineWidth: DishSize.padStroke
            ))
    }

    private func offset(of location: CGPoint?) -> CGVector? {
        let half = side / 2
        return location.map { CGVector(dx: ($0.x - half) / half, dy: ($0.y - half) / half) }
    }

    private var lit: (up: Bool, down: Bool, left: Bool, right: Bool) {
        guard let vector = offset(of: touch) else { return (false, false, false, false) }
        let major = max(abs(vector.dx), abs(vector.dy))
        let leans = { (component: CGFloat) in major > 0 && abs(component) >= major * DishSize.dpadDiagonal }
        return (
            leans(vector.dy) && vector.dy < 0,
            leans(vector.dy) && vector.dy > 0,
            leans(vector.dx) && vector.dx < 0,
            leans(vector.dx) && vector.dx > 0
        )
    }
}
