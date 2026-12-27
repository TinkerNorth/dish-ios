// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

// MARK: - The 5 canonical gamepad skins (D-73)

/// Convenience wrapper from `EmulatedPad` to its default canonical skin.
func gamepadCoverState(_ pad: EmulatedPad, words: L10n = .app) -> GamepadCoverState {
    gamepadCoverState(skin: PadSkin(emulatedPad: pad), words: words)
}

func gamepadCoverState(skin: PadSkin, words: L10n = .app) -> GamepadCoverState {
    switch skin {
    case .xbox: xboxLabels(micMuteLabel: words.micMuteLabel)
    case .xbox360: xbox360Labels(micMuteLabel: words.micMuteLabel)
    case .playStation: playStationLabels(hasMicMute: false, micMuteLabel: words.micMuteLabel)
    case .dualSense: playStationLabels(hasMicMute: true, micMuteLabel: words.micMuteLabel)
    case .switchPro: switchLabels(micMuteLabel: words.micMuteLabel)
    }
}

private func xboxLabels(micMuteLabel: String) -> GamepadCoverState {
    GamepadCoverState(
        leftShoulder: "LB",
        rightShoulder: "RB",
        leftTrigger: "LT",
        rightTrigger: "RT",
        top: FaceButtonState(button: .faceY, glyph: .letter("Y"), tint: DishTheme.padYellow),
        left: FaceButtonState(button: .faceX, glyph: .letter("X"), tint: DishTheme.padBlue),
        right: FaceButtonState(button: .faceB, glyph: .letter("B"), tint: DishTheme.padRed),
        bottom: FaceButtonState(button: .faceA, glyph: .letter("A"), tint: DishTheme.padGreen),
        leftThumb: "L3",
        rightThumb: "R3",
        hasLightbar: false,
        hasMicMute: false,
        micMuteLabel: micMuteLabel
    )
}

private func xbox360Labels(micMuteLabel: String) -> GamepadCoverState {
    GamepadCoverState(
        leftShoulder: "LB",
        rightShoulder: "RB",
        leftTrigger: "LT",
        rightTrigger: "RT",
        top: FaceButtonState(button: .faceY, glyph: .letter("Y"), tint: DishTheme.padYellow),
        left: FaceButtonState(button: .faceX, glyph: .letter("X"), tint: DishTheme.padBlue),
        right: FaceButtonState(button: .faceB, glyph: .letter("B"), tint: DishTheme.padRed),
        bottom: FaceButtonState(button: .faceA, glyph: .letter("A"), tint: DishTheme.padGreen),
        leftThumb: "LS",
        rightThumb: "RS",
        hasLightbar: false,
        hasMicMute: false,
        micMuteLabel: micMuteLabel
    )
}

private func playStationLabels(hasMicMute: Bool, micMuteLabel: String) -> GamepadCoverState {
    GamepadCoverState(
        leftShoulder: "L1",
        rightShoulder: "R1",
        leftTrigger: "L2",
        rightTrigger: "R2",
        top: FaceButtonState(button: .faceY, glyph: .symbol("triangle"), tint: DishTheme.padGreen),
        left: FaceButtonState(button: .faceX, glyph: .symbol("square"), tint: DishTheme.padPink),
        right: FaceButtonState(button: .faceB, glyph: .symbol("circle"), tint: DishTheme.padRed),
        bottom: FaceButtonState(button: .faceA, glyph: .symbol("xmark"), tint: DishTheme.padBlue),
        leftThumb: "L3",
        rightThumb: "R3",
        hasLightbar: true,
        hasMicMute: hasMicMute,
        micMuteLabel: micMuteLabel
    )
}

private func switchLabels(micMuteLabel: String) -> GamepadCoverState {
    GamepadCoverState(
        leftShoulder: "L",
        rightShoulder: "R",
        leftTrigger: "ZL",
        rightTrigger: "ZR",
        top: FaceButtonState(button: .faceY, glyph: .letter("X"), tint: DishTheme.onSurface),
        left: FaceButtonState(button: .faceX, glyph: .letter("Y"), tint: DishTheme.onSurface),
        right: FaceButtonState(button: .faceB, glyph: .letter("A"), tint: DishTheme.onSurface),
        bottom: FaceButtonState(button: .faceA, glyph: .letter("B"), tint: DishTheme.onSurface),
        leftThumb: "LS",
        rightThumb: "RS",
        hasLightbar: false,
        hasMicMute: false,
        micMuteLabel: micMuteLabel
    )
}

// MARK: - From a control's touch to the reducer's event

func padHold(_ button: WireButton, held: Bool) -> OnScreenPadEvent {
    held ? .press(button) : .release(button)
}

func stickMove(_ stick: PadStick, _ offset: CGVector?) -> OnScreenPadEvent {
    guard let offset else { return .stickReleased(stick) }
    return .stick(stick, x: Float(offset.dx), y: Float(offset.dy))
}

func clickStickEvents(_ stick: PadStick, _ offset: CGVector?) -> [OnScreenPadEvent] {
    let button = thumbButton(stick)
    guard let offset else { return [.stickReleased(stick), .release(button)] }
    return [.press(button), stickMove(stick, offset)]
}

func thumbButton(_ stick: PadStick) -> WireButton {
    switch stick {
    case .left: .leftThumb
    case .right: .rightThumb
    }
}

func railPull(_ trigger: PadTrigger, _ railY: Double?) -> OnScreenPadEvent {
    guard let railY else { return .triggerReleased(trigger) }
    return .trigger(trigger, railY: Float(railY))
}

func dpadMove(_ offset: CGVector?) -> OnScreenPadEvent {
    guard let offset else { return .dpadReleased }
    return .dpad(x: Float(offset.dx), y: Float(offset.dy))
}

func fingerMove(_ slot: Int, _ point: CGPoint?) -> TouchSurfaceEvent {
    let touchSlot: TouchSlot = slot == 0 ? .first : .second
    guard let point else { return .lifted(touchSlot) }
    return .finger(touchSlot, x: Float(point.x), y: Float(point.y))
}

func arrangeBorderColor(selected: Bool) -> Color {
    selected ? DishTheme.primary : DishTheme.outlineStrong
}
