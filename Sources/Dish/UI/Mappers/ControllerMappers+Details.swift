// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// The apply for this pad: its spinner while it runs, its word once it
/// ended, and Try again when it failed. Nil for another pad's, or none.
func applyRowState(_ apply: ApplyFact?, slotId: String, words: L10n = .app) -> ApplyRowState? {
    guard let apply, apply.slotId == slotId else { return nil }
    switch apply.progress {
    case .idle:
        return nil
    case .running:
        return ApplyRowState(
            text: words.applyingBinding,
            color: DishTheme.muted,
            spinner: true,
            retry: nil,
            connectionId: apply.connectionId
        )
    case .done:
        return ApplyRowState(
            text: words.bindingApplied,
            color: DishTheme.success,
            spinner: false,
            retry: nil,
            connectionId: apply.connectionId
        )
    case let .failed(failure):
        return ApplyRowState(
            text: applyFailureText(failure, words: words),
            color: DishTheme.error,
            spinner: false,
            retry: words.tryAgain,
            connectionId: apply.connectionId
        )
    }
}

/// Why a bind did not land.
func applyFailureText(_ failure: ApplyFailure, words: L10n = .app) -> String {
    switch failure {
    case .hostUnreachable: words.pcDidNotAnswer
    case .rejected: words.pcRefusedTheController
    case .padGone: words.controllerLeftBeforeApplied
    case .cancelled: words.bindingCancelled
    }
}

/// The words for each pick; iOS never offers the mouse, which keeps its word.
func trackpadPickText(_ pick: TouchpadPick, words: L10n = .app) -> String {
    switch pick {
    case .stick: words.rightStick
    case .pad: words.carriesTouchpad
    case .mouse: words.mouse
    case .off: words.off
    }
}

func functionTitle(_ feature: SlotSwitch, words: L10n = .app) -> String {
    switch feature {
    case .motion: words.setupMotion
    case .rumble: words.carriesRumble
    case .triggerEffects: words.adaptiveTriggers
    case .lightbar: words.lightBar
    case .playerLeds: words.playerLeds
    case .touchpad: words.carriesTouchpad
    }
}

func functionSymbol(_ feature: SlotSwitch) -> String {
    switch feature {
    case .motion: "gyroscope"
    case .rumble: "iphone.radiowaves.left.and.right"
    case .triggerEffects: "l2.button.roundedtop.horizontal"
    case .lightbar: "lightbulb"
    case .playerLeds: "person.crop.circle"
    case .touchpad: "hand.point.up.left"
    }
}

/// The word for the pad's family; a family the catalog has no pad for is a
/// plain controller.
func padFamilyName(_ family: PadFamily, words: L10n = .app) -> String {
    switch family {
    case .dualSense: words.dualSense
    case .dualShock4: words.dualShock4
    case .xbox: words.xboxWireless
    case .nintendo: words.nintendo
    case .other: words.controller
    }
}

func controllerRenameState(_ controller: ControllerFact, words: L10n) -> ControllerRenameState? {
    guard controller.link != .onScreen else { return nil }
    return ControllerRenameState(
        title: words.renameController,
        currentName: controller.name,
        placeholder: words.controllerNamePlaceholder,
        saveTitle: words.save,
        resetTitle: words.resetName,
        cancelTitle: words.cancel
    )
}

func controllerUnbindControl(_ controller: ControllerFact, words: L10n) -> UnbindControlState? {
    controller.destination.map { dest in
        UnbindControlState(
            title: words.unbind,
            isStreaming: dest.health == .online,
            confirmTitle: words.stopStreamingAndUnbind,
            confirmMessage: words.stopStreamingAndUnbindBody,
            confirmButton: words.unbind,
            cancelButton: words.cancel,
            toastMessage: words.controllerUnbound,
            undoTitle: words.undo,
            previousConnectionId: dest.id
        )
    }
}
