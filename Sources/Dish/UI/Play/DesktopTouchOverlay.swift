// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishSharedUI
import SwiftUI

/// Non-observable tracker for Desktop Mode drag & pinch gestures so 120 Hz
/// touch movement over live PC video triggers ZERO SwiftUI body diffs.
@MainActor
private final class DesktopTouchTracker {
    var lastPoint: CGPoint?
    var lastTwoFingerY: CGFloat?
    var threeFingerCandidate = false
}

/// D-99 Desktop Mode touch input layer over live PC video:
/// - `Trackpad` style: relative pointer drag + two-finger scroll + pinch-zoom
/// - `Direct touch` style: tap/drag maps directly to normalized `MSG_POINTER_ABS`
/// - Three-finger tap summons the D-96 Command Overlay alongside the summon handle
/// - Collapsible soft `Keyboard` accessory bar (`Esc`, `Tab`, `Ctrl`, `Alt`,
///   `Win`, arrows + UTF-8 OSK text injection).
struct DesktopTouchOverlay: View {
    let state: DesktopOverlayState
    @Binding var keyboardVisible: Bool
    @Binding var zoomScale: CGFloat
    let onPointerAbs: @MainActor (Float, Float, UInt8) -> Void
    let onPointerRel: @MainActor (Int16, Int16, UInt8, Int16, Int16) -> Void
    let onKey: @MainActor (Bool, UInt16) -> Void
    let onText: @MainActor (String) -> Void
    let onSummonOverlay: @MainActor () -> Void

    @State private var tracker = DesktopTouchTracker()
    @State private var draftText = ""
    @FocusState private var textFocused: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
                .contentShape(Rectangle())
                .onFingers(Rectangle()) { handleFingers($0) }
                .gesture(pinchGesture)
            if keyboardVisible {
                keyboardAccessoryBar
            }
        }
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoomScale = min(max(value.magnification, 1.0), 3.0)
            }
    }

    private var keyboardAccessoryBar: some View {
        VStack(spacing: DishSpace.s2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DishSpace.s2) {
                    ForEach(state.keyChips) { chip in
                        Button(chip.label) { pulseKey(chip.hidUsage) }
                            .buttonStyle(DesktopKeyChipStyle())
                    }
                }
                .padding(.horizontal, DishSpace.s4)
            }
            HStack(spacing: DishSpace.s3) {
                TextField(state.keyboardTitle, text: $draftText)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.onSurface)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($textFocused)
                    .onChange(of: draftText) { _, next in flushText(next) }
                    .onSubmit { pulseKey(0x28) }
                Button(state.doneTitle, action: dismissKeyboard)
                    .font(DishFont.fix)
                    .foregroundStyle(DishTheme.primary)
            }
            .padding(.horizontal, DishSpace.s5)
            .padding(.vertical, DishSpace.s3)
            .background(RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous).fill(DishTheme.surfaceFloating))
            .padding(.horizontal, DishSpace.page)
            .padding(.bottom, DishSpace.s4)
        }
        .onAppear { textFocused = true }
    }

    private func handleFingers(_ change: FingerChange) {
        if handleThreeFingerSummon(change) {
            return
        }
        if state.isDirectTouch {
            handleDirectTouch(change)
        } else {
            handleTrackpad(change)
        }
    }

    private func handleThreeFingerSummon(_ change: FingerChange) -> Bool {
        if change.fingers.count >= 3 {
            tracker.threeFingerCandidate = true
            tracker.lastPoint = nil
            tracker.lastTwoFingerY = nil
            return true
        }
        guard tracker.threeFingerCandidate else { return false }
        if change.fingers.isEmpty {
            tracker.threeFingerCandidate = false
            tracker.lastPoint = nil
            tracker.lastTwoFingerY = nil
            if let lift = change.lifts.first,
               isTap(lift, slop: DishSize.trackpadTapSlop, window: DishMotion.trackpadTapWindow)
            {
                onSummonOverlay()
            }
        }
        return true
    }

    private func handleDirectTouch(_ change: FingerChange) {
        let width = max(change.size.width, 1)
        let height = max(change.size.height, 1)
        if let lead = leadFinger(change.fingers) {
            let nx = Float(lead.location.x / width)
            let ny = Float(lead.location.y / height)
            onPointerAbs(nx, ny, ProtocolConstants.pointerButtonLeft)
            return
        }
        if let lift = change.lifts.first {
            let nx = Float(lift.lifted.x / width)
            let ny = Float(lift.lifted.y / height)
            onPointerAbs(nx, ny, 0)
        }
    }

    private func handleTrackpad(_ change: FingerChange) {
        if change.fingers.count >= 2 {
            let midY = (change.fingers[0].location.y + change.fingers[1].location.y) * 0.5
            if let prevY = tracker.lastTwoFingerY {
                let delta = Int16(clamping: Int((midY - prevY) * 6.0))
                if delta != 0 {
                    onPointerRel(0, 0, 0, delta, 0)
                }
            }
            tracker.lastTwoFingerY = midY
            tracker.lastPoint = nil
            return
        }
        tracker.lastTwoFingerY = nil
        if let lead = leadFinger(change.fingers) {
            if let prev = tracker.lastPoint {
                let dx = Int16(clamping: Int((lead.location.x - prev.x) * 1.6))
                let dy = Int16(clamping: Int((lead.location.y - prev.y) * 1.6))
                if hasPointerDelta(dx: dx, dy: dy) {
                    onPointerRel(dx, dy, 0, 0, 0)
                }
            }
            tracker.lastPoint = lead.location
        } else {
            tracker.lastPoint = nil
            if let lift = change.lifts.first, isTap(lift, slop: DishSize.trackpadTapSlop, window: DishMotion.trackpadTapWindow) {
                onPointerRel(0, 0, ProtocolConstants.pointerButtonLeft, 0, 0)
                onPointerRel(0, 0, 0, 0, 0)
            }
        }
    }

    private func pulseKey(_ hidUsage: UInt16) {
        onKey(true, hidUsage)
        onKey(false, hidUsage)
    }

    private func flushText(_ value: String) {
        guard !value.isEmpty else { return }
        onText(value)
        draftText = ""
    }

    private func dismissKeyboard() {
        textFocused = false
        keyboardVisible = false
    }
}

private struct DesktopKeyChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DishFont.monoDetail)
            .foregroundStyle(DishTheme.onSurface)
            .padding(.horizontal, DishSpace.s4)
            .frame(minHeight: DishSize.cardActionHeight)
            .background(Capsule().fill(DishTheme.surfaceFloating))
            .overlay(Capsule().strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke))
            .scaleEffect(pressedScale(pressed: configuration.isPressed))
            .animation(pressAnimation(pressed: configuration.isPressed), value: configuration.isPressed)
    }
}
