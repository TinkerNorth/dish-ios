// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// A control held over the kit's touch surface in its shape, from the first
/// finger's landing to the last one's lift.
private struct HoldTracking<Hit: Shape>: ViewModifier {
    let shape: Hit
    let onChange: (Bool) -> Void

    @State private var held = false

    func body(content: Content) -> some View {
        content.onFingers(shape) { hold(holding($0.fingers)) }
    }

    private func hold(_ isHeld: Bool) {
        guard isHeld != held else { return }
        held = isHeld
        onChange(isHeld)
    }
}

extension View {
    /// Reports a finger landing on this view within `shape` (true) and the
    /// last finger lifting (false).
    func onHold(_ shape: some Shape, _ onChange: @escaping (Bool) -> Void) -> some View {
        modifier(HoldTracking(shape: shape, onChange: onChange))
    }
}

/// A face button: a ring in the button's colour with its letter or glyph,
/// filled while held, translucent with contrast halo when `overlay == true`.
struct FaceButton: View {
    let state: FaceButtonState
    let size: CGFloat
    var overlay = false
    var hapticsEnabled = false
    let onChange: (Bool) -> Void

    @State private var held = false

    private var idleFill: Color {
        overlay ? DishTheme.padOverlayFill : DishTheme.surfaceDim
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(DishTheme.padGlow)
                .frame(width: size + DishSize.padGlow, height: size + DishSize.padGlow)
                .opacity(layerOpacity(shown: held))
            if overlay {
                Circle().stroke(DishTheme.padOverlayHalo, lineWidth: DishSize.padOverlayHaloStroke)
            }
            Circle()
                .fill(held ? state.tint : idleFill)
            Circle().stroke(state.tint, lineWidth: DishSize.padHeldStroke)
            glyph.foregroundStyle(held ? DishTheme.onPrimary : state.tint)
        }
        .frame(width: size, height: size)
        .onHold(Circle(), hold)
    }

    @ViewBuilder private var glyph: some View {
        switch state.glyph {
        case let .letter(letter): Text(letter).font(DishFont.padFace).lineLimit(1).minimumScaleFactor(0.65)
        case let .symbol(name): Image(systemName: name).font(DishFont.padFace).imageScale(.small)
        }
    }

    private func hold(_ isHeld: Bool) {
        held = isHeld
        if hapticsEnabled {
            if isHeld {
                PadHapticsEngine.shared.buttonPress()
            } else {
                PadHapticsEngine.shared.buttonRelease()
            }
        }
        onChange(isHeld)
    }
}

/// What a round control shows: a short label or a symbol.
enum RoundPadFace: Equatable {
    case label(String)
    case symbol(String)
}

/// A small round control: L3, R3 and the centre's View, Guide and Menu.
struct RoundPadButton: View {
    let face: RoundPadFace
    var size: CGFloat = DishSize.padRound
    var overlay = false
    var hapticsEnabled = false
    let onChange: (Bool) -> Void

    @State private var held = false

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
        ZStack {
            if overlay {
                Circle().stroke(DishTheme.padOverlayHalo, lineWidth: DishSize.padOverlayHaloStroke)
            }
            Circle().fill(held ? activeFill : idleFill)
            Circle().stroke(held ? DishTheme.primary : idleStroke, lineWidth: DishSize.padStroke)
            content.foregroundStyle(held ? DishTheme.primary : DishTheme.muted)
        }
        .frame(width: size, height: size)
        .onHold(Circle(), hold)
    }

    @ViewBuilder private var content: some View {
        switch face {
        case let .label(text): Text(text).font(DishFont.padSmall).lineLimit(1).minimumScaleFactor(0.7)
        case let .symbol(name): Image(systemName: name).font(DishFont.headline).imageScale(.small)
        }
    }

    private func hold(_ isHeld: Bool) {
        held = isHeld
        if hapticsEnabled, isHeld {
            PadHapticsEngine.shared.tick()
        }
        onChange(isHeld)
    }
}

/// A shoulder button along the top edge: a capsule with its name.
struct ShoulderButton: View {
    let title: String
    var width: CGFloat = DishSize.padShoulderWidth
    var height: CGFloat = DishSize.padShoulderHeight
    var overlay = false
    var hapticsEnabled = false
    let onChange: (Bool) -> Void

    @State private var held = false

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
        Text(title)
            .font(DishFont.padLabel)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(held ? DishTheme.primary : DishTheme.onSurface)
            .frame(width: width, height: height)
            .background(Capsule().fill(held ? activeFill : idleFill))
            .overlay(Capsule().stroke(held ? DishTheme.primary : idleStroke, lineWidth: DishSize.padStroke))
            .onHold(Capsule(), hold)
    }

    private func hold(_ isHeld: Bool) {
        held = isHeld
        if hapticsEnabled {
            if isHeld {
                PadHapticsEngine.shared.buttonPress()
            } else {
                PadHapticsEngine.shared.buttonRelease()
            }
        }
        onChange(isHeld)
    }
}

/// A large rounded panel held like a button: the mouse's Left and Right,
/// and the touchpad's click zones.
struct HoldPanel: View {
    let title: String
    var overlay = false
    let onChange: (Bool) -> Void

    @State private var held = false

    private var idleFill: Color {
        overlay ? DishTheme.padOverlayFill : DishTheme.surface
    }

    private var activeFill: Color {
        overlay ? DishTheme.padOverlayActiveFill : DishTheme.primaryFill
    }

    private var idleStroke: Color {
        overlay ? DishTheme.padOverlayStroke : DishTheme.outline
    }

    var body: some View {
        RoundedRectangle(cornerRadius: DishSize.mouseCorner)
            .fill(held ? activeFill : idleFill)
            .overlay(RoundedRectangle(cornerRadius: DishSize.mouseCorner).stroke(
                held ? DishTheme.primary : idleStroke,
                lineWidth: DishSize.padStroke
            ))
            .overlay(Text(title).font(DishFont.headline).foregroundStyle(DishTheme.onSurface))
            .onHold(RoundedRectangle(cornerRadius: DishSize.mouseCorner), hold)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
    }

    private func hold(_ isHeld: Bool) {
        held = isHeld
        onChange(isHeld)
    }
}
