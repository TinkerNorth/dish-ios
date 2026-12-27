// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Where a finger is across a surface: -1...1 on each axis from its centre,
/// y down.
private func across(_ location: CGPoint, in size: CGSize) -> CGPoint {
    let width = max(size.width, 1)
    let height = max(size.height, 1)
    return CGPoint(x: location.x / width * 2 - 1, y: location.y / height * 2 - 1)
}

/// The touchpad's slots: the reducer's first and second finger.
private let touchpadSlots = 2

/// The mouse's move pad: one finger, a ring under it, and the hint at the
/// bottom. It reports where the finger is across the pad, nil on release.
struct MovePad: View {
    let hint: String
    let onMove: (CGPoint?) -> Void

    @State private var touch: CGPoint?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DishSize.mouseCorner).fill(DishTheme.surface)
            RoundedRectangle(cornerRadius: DishSize.mouseCorner).stroke(DishTheme.outline, lineWidth: DishSize.padStroke)
            VStack {
                Spacer()
                Text(hint).font(DishFont.detail).foregroundStyle(DishTheme.muted).padding(.bottom, DishSpace.s8)
            }
            if let touch {
                Circle()
                    .stroke(DishTheme.primary, lineWidth: DishSize.padHeldStroke)
                    .background(Circle().fill(DishTheme.padGlow))
                    .frame(width: DishSize.pointerRing, height: DishSize.pointerRing)
                    .position(touch)
            }
        }
        .onFingers(RoundedRectangle(cornerRadius: DishSize.mouseCorner)) { follow(leadFinger($0.fingers)?.location, in: $0.size) }
    }

    /// The lead finger's place across the pad, once per change.
    private func follow(_ location: CGPoint?, in size: CGSize) {
        guard location != touch else { return }
        touch = location
        onMove(location.map { across($0, in: size) })
    }
}

/// The mouse's scroll strip: ruled lines and its name between two
/// chevrons. It reports how far the finger moved since the last report, in
/// points, down positive.
struct ScrollStrip: View {
    let title: String
    let upSymbol: String
    let downSymbol: String
    let onScroll: (Double) -> Void

    @State private var last: Finger?

    var body: some View {
        RoundedRectangle(cornerRadius: DishSize.mouseCorner)
            .fill(last == nil ? DishTheme.surfaceDim : DishTheme.primaryFill)
            .overlay(RoundedRectangle(cornerRadius: DishSize.mouseCorner).stroke(DishTheme.outline, lineWidth: DishSize.padStroke))
            .overlay(label)
            .onFingers(RoundedRectangle(cornerRadius: DishSize.mouseCorner)) { follow(leadFinger($0.fingers)) }
    }

    private var label: some View {
        HStack(spacing: DishSpace.s3) {
            Image(systemName: upSymbol)
            Text(title).lineLimit(1).minimumScaleFactor(0.7)
            Image(systemName: downSymbol)
        }
        .font(DishFont.body)
        .foregroundStyle(DishTheme.muted)
        .padding(.horizontal, DishSpace.s2)
    }

    /// The lead finger's travel since the last report; a finger that only
    /// landed or lifted scrolled nothing.
    private func follow(_ lead: Finger?) {
        let step = scrollStep(from: last, to: lead)
        last = lead
        if step != 0 {
            onScroll(Double(step))
        }
    }
}

/// The touchpad's surface: up to two fingers, each in its own slot until it
/// lifts. It reports a slot's finger across the surface, nil on its lift.
struct TwoFingerSurface: View {
    let hint: String
    let onFinger: (Int, CGPoint?) -> Void

    @State private var slotBuffer = TouchSlotBuffer(capacity: touchpadSlots)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DishSize.mouseCorner).fill(DishTheme.surface)
            RoundedRectangle(cornerRadius: DishSize.mouseCorner).stroke(DishTheme.outline, lineWidth: DishSize.padStroke)
            Text(hint).font(DishFont.detail).foregroundStyle(DishTheme.muted)
        }
        .onFingers(RoundedRectangle(cornerRadius: DishSize.mouseCorner)) { follow($0) }
    }

    private func follow(_ change: FingerChange) {
        slotBuffer.step(over: change.fingers, slots: touchpadSlots)
        report(freed: slotBuffer.freed, moved: slotBuffer.moved, in: change.size, to: onFinger)
    }
}

/// The gamepad's touchpad, a DualShock's or a DualSense's: up to two fingers
/// in their slots, each under a ring, and a tap on it for its click.
struct Trackpad: View {
    let size: CGSize
    let onFinger: (Int, CGPoint?) -> Void
    let onTap: () -> Void

    @State private var slotBuffer = TouchSlotBuffer(capacity: touchpadSlots)
    @State private var slotted: [SlotFinger] = []

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DishSize.padCorner).fill(DishTheme.surface)
            RoundedRectangle(cornerRadius: DishSize.padCorner).stroke(DishTheme.outline, lineWidth: DishSize.padStroke)
            ForEach(slotted, id: \.id) { finger in
                Circle()
                    .stroke(DishTheme.primary, lineWidth: DishSize.padHeldStroke)
                    .background(Circle().fill(DishTheme.padGlow))
                    .frame(width: DishSize.pointerRing, height: DishSize.pointerRing)
                    .position(finger.location)
            }
        }
        .frame(width: size.width, height: size.height)
        .onFingers(RoundedRectangle(cornerRadius: DishSize.padCorner)) { follow($0) }
    }

    private func follow(_ change: FingerChange) {
        slotBuffer.step(over: change.fingers, slots: touchpadSlots)
        if slotted != slotBuffer.slotted {
            slotted = slotBuffer.slotted
        }
        report(freed: slotBuffer.freed, moved: slotBuffer.moved, in: change.size, to: onFinger)
        var idx = 0
        while idx < change.lifts.count {
            let lift = change.lifts[idx]
            if isTap(lift, slop: DishSize.trackpadTapSlop, window: DishMotion.trackpadTapWindow) {
                onTap()
            }
            idx += 1
        }
    }
}

/// A slot step reported, the freed slots first so one that came free is
/// taken in the same change.
private func report(freed: [Int], moved: [SlotFinger], in size: CGSize, to onFinger: (Int, CGPoint?) -> Void) {
    var idx = 0
    while idx < freed.count {
        onFinger(freed[idx], nil)
        idx += 1
    }
    idx = 0
    while idx < moved.count {
        let finger = moved[idx]
        onFinger(finger.slot, across(finger.location, in: size))
        idx += 1
    }
}

/// The PC the play screens send to: the Satellite glyph, its name in mono,
/// a dot and the round trip. Shrinks and truncates cleanly on narrow widths
/// without forcing `.fixedSize()`.
struct PlayPill: View {
    let state: PlayPillState
    let symbol: String
    var height: CGFloat = DishSize.padRound

    var body: some View {
        HStack(spacing: DishSpace.s3) {
            Image(systemName: symbol).foregroundStyle(DishTheme.brandGlyph)
            Text(state.pcName)
                .font(DishFont.padLabel)
                .foregroundStyle(DishTheme.onSurface)
                .truncationMode(.tail)
            StatusMarkView(mark: state.mark)
            if !state.detail.isEmpty {
                Text(state.detail)
                    .font(DishFont.monoDetail)
                    .foregroundStyle(state.detailColor)
                    .truncationMode(.tail)
                    .layoutPriority(1)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, DishSpace.s5)
        .frame(minWidth: 0, minHeight: height, maxHeight: height)
        .background(Capsule().fill(DishTheme.surface))
        .overlay(Capsule().stroke(DishTheme.outline, lineWidth: DishSize.padStroke))
        .accessibilityElement(children: .combine)
    }
}
