// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController

/// Pure, nonisolated GameController profile mapping, RT input-queue handler
/// installation (buttons, paddles, IMU motion, DualSense/DS4 touchpad), and
/// DualSense/Lightbar/Player-LED return-path value translation.
enum GameControllerProfileMapper {

    struct PaddleInputs {
        let one: GCControllerButtonInput
        let two: GCControllerButtonInput
        let three: GCControllerButtonInput
        let four: GCControllerButtonInput
    }

    struct TouchpadInputs {
        let primary: GCControllerDirectionPad
        let secondary: GCControllerDirectionPad
        let button: GCControllerButtonInput
    }

    // MARK: - Capability & Profile Detection

    @MainActor
    static func detectCapabilities(_ controller: GCController, pad: GCExtendedGamepad) -> ControllerCapabilities {
        let dualSense = pad is GCDualSenseGamepad
        return ControllerCapabilities(
            hasMotion: controller.motion != nil,
            hasTouchpad: touchpadInputs(pad) != nil,
            hasRumble: controller.haptics != nil,
            hasLightbar: controller.light != nil,
            hasBattery: controller.battery != nil,
            hasTriggerEffects: dualSense,
            hasPlayerLeds: dualSense,
            hasExtendedButtons: paddleInputs(pad) != nil,
            motors: hapticMotors(controller.haptics?.supportedLocalities ?? [])
        )
    }

    static func touchpadInputs(_ pad: GCExtendedGamepad) -> TouchpadInputs? {
        if let dualSense = pad as? GCDualSenseGamepad {
            return TouchpadInputs(
                primary: dualSense.touchpadPrimary,
                secondary: dualSense.touchpadSecondary,
                button: dualSense.touchpadButton
            )
        }
        if let dualShock = pad as? GCDualShockGamepad {
            return TouchpadInputs(
                primary: dualShock.touchpadPrimary,
                secondary: dualShock.touchpadSecondary,
                button: dualShock.touchpadButton
            )
        }
        return nil
    }

    static func paddleInputs(_ pad: GCExtendedGamepad) -> PaddleInputs? {
        guard let xbox = pad as? GCXboxGamepad,
              let one = xbox.paddleButton1,
              let two = xbox.paddleButton2,
              let three = xbox.paddleButton3,
              let four = xbox.paddleButton4 else { return nil }
        return PaddleInputs(one: one, two: two, three: three, four: four)
    }

    static func heldPaddles(_ paddles: PaddleInputs?) -> UInt32 {
        guard let paddles else { return 0 }
        let rightUpper = paddles.one.isPressed ? ProtocolConstants.extButtonRightPaddle1 : 0
        let rightLower = paddles.two.isPressed ? ProtocolConstants.extButtonRightPaddle2 : 0
        let leftUpper = paddles.three.isPressed ? ProtocolConstants.extButtonLeftPaddle1 : 0
        let leftLower = paddles.four.isPressed ? ProtocolConstants.extButtonLeftPaddle2 : 0
        return rightUpper | rightLower | leftUpper | leftLower
    }

    // MARK: - Hot-Path Handlers (Run on Controller's Dedicated Input Queue)

    static func installReportHandler(pad: GCExtendedGamepad, feed: PadFeed) {
        let paddles = paddleInputs(pad)
        pad.valueChangedHandler = { pad, _ in
            pushReport(pad: pad, paddles: paddles, feed: feed)
        }
    }

    static func pushReport(pad: GCExtendedGamepad, paddles: PaddleInputs?, feed: PadFeed) {
        feed.publishIfChanged(wireReport(padSample(pad, paddles: paddles)))
    }

    static func padSample(_ pad: GCExtendedGamepad, paddles: PaddleInputs? = nil) -> PadSample {
        PadSample(
            leftX: pad.leftThumbstick.xAxis.value,
            leftY: pad.leftThumbstick.yAxis.value,
            rightX: pad.rightThumbstick.xAxis.value,
            rightY: pad.rightThumbstick.yAxis.value,
            leftTrigger: pad.leftTrigger.value,
            rightTrigger: pad.rightTrigger.value,
            pressed: heldButtons(pad),
            extButtons: heldPaddles(paddles)
        )
    }

    static func heldButtons(_ pad: GCExtendedGamepad) -> WireButtonWord {
        var word = WireButtonWord()
        word.insert(.faceA, held: pad.buttonA.isPressed)
        word.insert(.faceB, held: pad.buttonB.isPressed)
        word.insert(.faceX, held: pad.buttonX.isPressed)
        word.insert(.faceY, held: pad.buttonY.isPressed)
        word.insert(.leftShoulder, held: pad.leftShoulder.isPressed)
        word.insert(.rightShoulder, held: pad.rightShoulder.isPressed)
        word.insert(.start, held: pad.buttonMenu.isPressed)
        word.insert(.dpadUp, held: pad.dpad.up.isPressed)
        word.insert(.dpadDown, held: pad.dpad.down.isPressed)
        word.insert(.dpadLeft, held: pad.dpad.left.isPressed)
        word.insert(.dpadRight, held: pad.dpad.right.isPressed)
        word.insert(.back, held: pad.buttonOptions?.isPressed == true)
        word.insert(.guide, held: pad.buttonHome?.isPressed == true)
        word.insert(.leftThumb, held: pad.leftThumbstickButton?.isPressed == true)
        word.insert(.rightThumb, held: pad.rightThumbstickButton?.isPressed == true)
        return word
    }

    static func installMotionHandler(controller: GCController, feed: PadFeed) {
        guard let motion = controller.motion else { return }
        if motion.sensorsRequireManualActivation {
            motion.sensorsActive = true
        }
        motion.valueChangedHandler = { motion in
            pushMotion(motion: motion, feed: feed)
        }
    }

    static func pushMotion(motion: GCMotion, feed: PadFeed) {
        let haveGyro = motion.hasRotationRate
        let haveAccel = motion.hasGravityAndUserAcceleration
        guard haveGyro || haveAccel else { return }
        let rate = motion.rotationRate
        let gravity = motion.gravity
        let userAccel = motion.userAcceleration
        let sample = gcMotionToWire(
            rotationRateRad: haveGyro ? MotionAxes(x: rate.x, y: rate.y, z: rate.z) : .zero,
            gravity: haveAccel ? MotionAxes(x: gravity.x, y: gravity.y, z: gravity.z) : .zero,
            userAccel: haveAccel ? MotionAxes(x: userAccel.x, y: userAccel.y, z: userAccel.z) : .zero
        )
        feed.publishMotion(sample)
    }

    static func installTouchpadHandlers(pad: GCExtendedGamepad, feed: PadFeed) {
        guard let touchpad = touchpadInputs(pad) else { return }
        let rebuild: () -> Void = {
            pushTouchpad(touchpad: touchpad, feed: feed)
        }
        touchpad.primary.valueChangedHandler = { _, _, _ in rebuild() }
        touchpad.secondary.valueChangedHandler = { _, _, _ in rebuild() }
        touchpad.button.valueChangedHandler = { _, _, _ in rebuild() }
    }

    static func pushTouchpad(touchpad: TouchpadInputs, feed: PadFeed) {
        let primary = touchpad.primary
        let secondary = touchpad.secondary
        let finger0Active = primary.xAxis.value != 0 || primary.yAxis.value != 0
        let finger1Active = secondary.xAxis.value != 0 || secondary.yAxis.value != 0
        let position0 = gcTouchpadAxisToWire(x: primary.xAxis.value, y: primary.yAxis.value)
        let position1 = gcTouchpadAxisToWire(x: secondary.xAxis.value, y: secondary.yAxis.value)
        let ids = feed.advanceTouchIds(finger0Active: finger0Active, finger1Active: finger1Active)
        let sample = TouchpadSample(
            finger0: TouchpadFinger(active: finger0Active, id: ids.finger0, x: position0.x, y: position0.y),
            finger1: TouchpadFinger(active: finger1Active, id: ids.finger1, x: position1.x, y: position1.y),
            buttonPressed: touchpad.button.isPressed
        )
        feed.publishTouchpad(sample)
    }

    // MARK: - Return-Path Translations

    static func play(_ effect: DualSenseTriggerEffect, on trigger: GCDualSenseAdaptiveTrigger) {
        switch effect {
        case .off:
            trigger.setModeOff()
        case let .feedback(startPosition, strength):
            trigger.setModeFeedbackWithStartPosition(startPosition, resistiveStrength: strength)
        case let .positionalFeedback(strengths):
            trigger.setModeFeedback(resistiveStrengths: positionalStrengths(strengths))
        case let .weapon(startPosition, endPosition, strength):
            trigger.setModeWeaponWithStartPosition(startPosition, endPosition: endPosition, resistiveStrength: strength)
        case let .vibration(startPosition, amplitude, frequency):
            trigger.setModeVibrationWithStartPosition(startPosition, amplitude: amplitude, frequency: frequency)
        case let .positionalVibration(amplitudes, frequency):
            trigger.setModeVibration(amplitudes: positionalAmplitudes(amplitudes), frequency: frequency)
        }
    }

    static func positionalStrengths(_ values: [Float]) -> GCDualSenseAdaptiveTrigger.PositionalResistiveStrengths {
        var out = GCDualSenseAdaptiveTrigger.PositionalResistiveStrengths()
        withUnsafeMutableBytes(of: &out.values) { raw in
            let zones = raw.bindMemory(to: Float.self)
            for (index, value) in values.prefix(zones.count).enumerated() {
                zones[index] = value
            }
        }
        return out
    }

    static func positionalAmplitudes(_ values: [Float]) -> GCDualSenseAdaptiveTrigger.PositionalAmplitudes {
        var out = GCDualSenseAdaptiveTrigger.PositionalAmplitudes()
        withUnsafeMutableBytes(of: &out.values) { raw in
            let zones = raw.bindMemory(to: Float.self)
            for (index, value) in values.prefix(zones.count).enumerated() {
                zones[index] = value
            }
        }
        return out
    }

    static func playerIndex(for player: Int) -> GCControllerPlayerIndex {
        switch player {
        case 1: .index1
        case 2: .index2
        case 3: .index3
        case 4: .index4
        default: .indexUnset
        }
    }

    static func player(of index: GCControllerPlayerIndex) -> Int {
        switch index {
        case .index1: 1
        case .index2: 2
        case .index3: 3
        case .index4: 4
        case .indexUnset: 0
        @unknown default: 0
        }
    }

    static func benchColour(_ colour: GCColor) -> BenchColour {
        BenchColour(red: colourByte(colour.red), green: colourByte(colour.green), blue: colourByte(colour.blue))
    }

    private static func colourByte(_ fraction: Float) -> UInt8 {
        UInt8((min(max(fraction, 0), 1) * 255).rounded())
    }
}

extension WireButtonWord {
    /// Sets the button's bit when it is held.
    mutating func insert(_ button: WireButton, held: Bool) {
        if held {
            insert(button)
        }
    }
}

/// The motors a pad's haptics reach, by the localities it reports
/// (`GCDeviceHaptics.supportedLocalities`).
func hapticMotors(_ localities: Set<GCHapticsLocality>) -> BenchReach {
    let motors: [(GCHapticsLocality, BenchReach)] = [
        (.leftHandle, .strongMotor),
        (.rightHandle, .weakMotor),
        (.leftTrigger, .leftTriggerMotor),
        (.rightTrigger, .rightTriggerMotor)
    ]
    return motors.filter { localities.contains($0.0) }.reduce(into: BenchReach()) { $0.formUnion($1.1) }
}

/// The family a product category names: the framework's three constants,
/// then Nintendo's pads by their words, else a generic pad.
func padFamily(productCategory: String, vendorName: String?) -> PadFamily {
    switch productCategory {
    case GCProductCategoryDualSense: .dualSense
    case GCProductCategoryDualShock4: .dualShock4
    case GCProductCategoryXboxOne: .xbox
    default: namedPadFamily(productCategory: productCategory, vendorName: vendorName)
    }
}

/// The base when it is free, else the lowest free `#n`.
func lowestFreeSlotId(base: String, taken: Set<String>) -> String {
    guard taken.contains(base) else { return base }
    var ordinal = 1
    while taken.contains("\(base)#\(ordinal)") {
        ordinal += 1
    }
    return "\(base)#\(ordinal)"
}

/// The name a pad is listed under, read back from its slot id when the pad
/// is not attached: the vendor's name, or the product category for a pad
/// that names no vendor.
package func padName(fromSlotId slotId: String) -> String {
    guard slotId.hasPrefix(GameControllerInput.slotIdPrefix), let split = slotId.lastIndex(of: ":") else { return slotId }
    let vendor = String(slotId[slotId.index(slotId.startIndex, offsetBy: GameControllerInput.slotIdPrefix.count) ..< split])
    let category = String(slotId[slotId.index(after: split)...].prefix { $0 != "#" })
    return vendor == GameControllerInput.unknownVendor ? category : vendor
}
