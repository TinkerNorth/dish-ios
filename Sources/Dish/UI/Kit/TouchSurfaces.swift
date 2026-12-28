// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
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

/// Non-observable reference box tracking last reported point on `MovePad` so
/// 120 Hz pointer drags incur ZERO SwiftUI body diffs.
@MainActor
private final class MovePadTracker {
    var lastLocation: CGPoint?
}

/// Non-observable reference box tracking last finger on `ScrollStrip` so
/// 120 Hz scrolling only flips `@State` on press/release (not per move).
@MainActor
private final class ScrollStripTracker {
    var lastFinger: Finger?
}

/// The mouse's move pad: one finger, a CALayer ring under it (zero 120 Hz
/// SwiftUI diffing), and the hint at the bottom. Reports across `-1...1`, nil on release.
struct MovePad: View {
    let hint: String
    var overlay = false
    let onMove: (CGPoint?) -> Void

    @State private var tracker = MovePadTracker()

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DishSize.mouseCorner).fill(overlay ? DishTheme.padOverlayFill : DishTheme.surface)
            RoundedRectangle(cornerRadius: DishSize.mouseCorner).stroke(
                overlay ? DishTheme.padOverlayStroke : DishTheme.outline,
                lineWidth: DishSize.padStroke
            )
            VStack {
                Spacer()
                Text(hint).font(DishFont.detail).foregroundStyle(DishTheme.muted).padding(.bottom, DishSpace.s8)
            }
        }
        .onFingers(RoundedRectangle(cornerRadius: DishSize.mouseCorner), ringStyle: .single) {
            follow(leadFinger($0.fingers)?.location, in: $0.size)
        }
    }

    /// The lead finger's place across the pad, once per change.
    private func follow(_ location: CGPoint?, in size: CGSize) {
        guard location != tracker.lastLocation else { return }
        tracker.lastLocation = location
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
    var overlay = false
    let onScroll: (Double) -> Void

    @State private var tracker = ScrollStripTracker()
    @State private var active = false

    private var idleFill: Color {
        overlay ? DishTheme.padOverlayFill : DishTheme.surfaceDim
    }

    private var activeFill: Color {
        overlay ? DishTheme.padOverlayActiveFill : DishTheme.primaryFill
    }

    var body: some View {
        RoundedRectangle(cornerRadius: DishSize.mouseCorner)
            .fill(active ? activeFill : idleFill)
            .overlay(RoundedRectangle(cornerRadius: DishSize.mouseCorner).stroke(
                overlay ? DishTheme.padOverlayStroke : DishTheme.outline,
                lineWidth: DishSize.padStroke
            ))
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
        let step = scrollStep(from: tracker.lastFinger, to: lead)
        tracker.lastFinger = lead
        let isNowActive = lead != nil
        if active != isNowActive {
            active = isNowActive
        }
        if step != 0 {
            onScroll(Double(step))
        }
    }
}

/// The touchpad's surface: up to two fingers, each in its own slot until it
/// lifts. It reports a slot's finger across the surface, nil on its lift.
struct TwoFingerSurface: View {
    let hint: String
    var overlay = false
    let onFinger: (Int, CGPoint?) -> Void

    @State private var slotBuffer = TouchSlotBuffer(capacity: touchpadSlots)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DishSize.mouseCorner).fill(overlay ? DishTheme.padOverlayFill : DishTheme.surface)
            RoundedRectangle(cornerRadius: DishSize.mouseCorner).stroke(
                overlay ? DishTheme.padOverlayStroke : DishTheme.outline,
                lineWidth: DishSize.padStroke
            )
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
/// in their slots, each under a zero-diff CALayer ring, and a tap for its click.
struct Trackpad: View {
    let size: CGSize
    var overlay = false
    let onFinger: (Int, CGPoint?) -> Void
    let onTap: () -> Void

    @State private var slotBuffer = TouchSlotBuffer(capacity: touchpadSlots)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DishSize.padCorner).fill(overlay ? DishTheme.padOverlayFill : DishTheme.surface)
            RoundedRectangle(cornerRadius: DishSize.padCorner).stroke(
                overlay ? DishTheme.padOverlayStroke : DishTheme.outline,
                lineWidth: DishSize.padStroke
            )
        }
        .frame(width: size.width, height: size.height)
        .onFingers(RoundedRectangle(cornerRadius: DishSize.padCorner), ringStyle: .dual) { follow($0) }
    }

    private func follow(_ change: FingerChange) {
        slotBuffer.step(over: change.fingers, slots: touchpadSlots)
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
