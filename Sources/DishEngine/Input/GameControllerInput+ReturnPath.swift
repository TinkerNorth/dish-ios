// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController

/// Return-path command entry points and static profile-mapping forwarders
/// preserving test & actuator seams on `GameControllerInput`.
extension GameControllerInput {
    typealias PaddleInputs = GameControllerProfileMapper.PaddleInputs
    typealias TouchpadInputs = GameControllerProfileMapper.TouchpadInputs

    package func applyLightbar(deviceId: String, red: UInt8, green: UInt8, blue: UInt8) {
        feedback.pad(for: deviceId).post(lightbarRed: red, green: green, blue: blue)
    }

    package func applyRumble(deviceId: String, strongMagnitude: UInt16, weakMagnitude: UInt16, durationMs: UInt16) {
        feedback.pad(for: deviceId).post(rumbleStrong: strongMagnitude, weak: weakMagnitude, durationMs: durationMs)
    }

    package func applyTriggerEffects(deviceId: String, left: [UInt8], right: [UInt8]) {
        feedback.pad(for: deviceId).post(triggerEffectsLeft: left, right: right)
    }

    package func applyPlayerLeds(deviceId: String, player: Int) {
        feedback.pad(for: deviceId).post(player: player)
    }

    nonisolated static func paddleInputs(_ pad: GCExtendedGamepad) -> PaddleInputs? {
        GameControllerProfileMapper.paddleInputs(pad)
    }

    nonisolated static func pushReport(pad: GCExtendedGamepad, paddles: PaddleInputs?, feed: PadFeed) {
        GameControllerProfileMapper.pushReport(pad: pad, paddles: paddles, feed: feed)
    }

    nonisolated static func padSample(_ pad: GCExtendedGamepad, paddles: PaddleInputs? = nil) -> PadSample {
        GameControllerProfileMapper.padSample(pad, paddles: paddles)
    }

    nonisolated static func heldButtons(_ pad: GCExtendedGamepad) -> WireButtonWord {
        GameControllerProfileMapper.heldButtons(pad)
    }

    nonisolated static func play(_ effect: DualSenseTriggerEffect, on trigger: GCDualSenseAdaptiveTrigger) {
        GameControllerProfileMapper.play(effect, on: trigger)
    }

    nonisolated static func positionalStrengths(_ values: [Float]) -> GCDualSenseAdaptiveTrigger.PositionalResistiveStrengths {
        GameControllerProfileMapper.positionalStrengths(values)
    }

    nonisolated static func positionalAmplitudes(_ values: [Float]) -> GCDualSenseAdaptiveTrigger.PositionalAmplitudes {
        GameControllerProfileMapper.positionalAmplitudes(values)
    }

    nonisolated static func playerIndex(for player: Int) -> GCControllerPlayerIndex {
        GameControllerProfileMapper.playerIndex(for: player)
    }

    nonisolated static func player(of index: GCControllerPlayerIndex) -> Int {
        GameControllerProfileMapper.player(of: index)
    }

    nonisolated static func benchColour(_ colour: GCColor) -> BenchColour {
        GameControllerProfileMapper.benchColour(colour)
    }
}
