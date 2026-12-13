// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// One capability row in the F1–F3 matrix (shared by ControllerPage and BindingEditorPage).
struct CapabilityMatrixRow: Equatable, Identifiable {
    let feature: CapFeature
    let title: String
    let statusText: String
    let detailText: String?
    let statusColor: Color

    var id: CapFeature {
        feature
    }
}

/// N-14 dirty leave guard confirmation state.
struct DiscardChangesDialogState: Equatable {
    let title: String
    let message: String
    let keepEditing: String
    let discard: String
}

/// Draft destination choice in BindingEditorPage.
struct DraftDestinationOption: Equatable, Identifiable {
    let id: String
    let name: String
    let selected: Bool
    let online: Bool
}

/// Complete immutable state for BindingEditorPage (M-2 draft editor, D-5 per-PC memory,
/// live F1–F3 preview, ApplyOverlay, persistent ErrorBanner, N-14 dirty leave guard).
struct BindingEditorPageState: Equatable {
    let title: String
    let controllerName: String
    let destinationTitle: String
    let destinations: [DraftDestinationOption]
    let findPCTitle: String
    let emulateTitle: String
    let emulateAs: EmulatedPad
    let emulateOptions: [EmulateOption]
    let rememberedHint: String?
    let capabilitiesTitle: String
    let capabilities: [CapabilityMatrixRow]
    let applyTitle: String
    let canApply: Bool
    let hasChanges: Bool
    let applying: Bool
    let applyingTitle: String
    let appliedDone: Bool
    let appliedToast: String
    let cancelTitle: String
    let errorBanner: String?
    let discardDialog: DiscardChangesDialogState
    let goneMessage: String?
}

func bindingEditorPageState(
    controllers: [ControllerFact],
    paired: [ConnectionFact],
    apply: ApplyFact? = nil,
    forwarding: ForwardingFlags = ForwardingFlags(),
    id: String,
    draftDestinationId: String?,
    draftEmulateAs: EmulatedPad,
    rememberedEmulateAs: EmulatedPad? = nil,
    words: L10n = .app
) -> BindingEditorPageState {
    let discard = DiscardChangesDialogState(
        title: words.discardBindingChanges,
        message: words.discardBindingChangesBody,
        keepEditing: words.keepEditing,
        discard: words.discard
    )
    guard let controller = controllers.first(where: { $0.id == id }) else {
        return goneBindingEditorState(draftEmulateAs: draftEmulateAs, discard: discard, words: words)
    }
    return liveBindingEditorState(
        controller: controller,
        paired: paired,
        apply: apply,
        forwarding: forwarding,
        draft: BindingDraftSelection(destinationId: draftDestinationId, emulateAs: draftEmulateAs, remembered: rememberedEmulateAs),
        discard: discard,
        words: words
    )
}

private struct BindingDraftSelection {
    let destinationId: String?
    let emulateAs: EmulatedPad
    let remembered: EmulatedPad?
}

private func goneBindingEditorState(
    draftEmulateAs: EmulatedPad,
    discard: DiscardChangesDialogState,
    words: L10n
) -> BindingEditorPageState {
    BindingEditorPageState(
        title: words.configureBinding,
        controllerName: words.controller,
        destinationTitle: words.destination,
        destinations: [],
        findPCTitle: words.findAPC,
        emulateTitle: words.setupEmulateAs,
        emulateAs: draftEmulateAs,
        emulateOptions: [],
        rememberedHint: nil,
        capabilitiesTitle: words.capabilitiesSection,
        capabilities: [],
        applyTitle: words.apply,
        canApply: false,
        hasChanges: false,
        applying: false,
        applyingTitle: words.applyingBinding,
        appliedDone: false,
        appliedToast: words.bindingApplied,
        cancelTitle: words.cancel,
        errorBanner: nil,
        discardDialog: discard,
        goneMessage: words.controllerGone
    )
}

private func liveBindingEditorState(
    controller: ControllerFact,
    paired: [ConnectionFact],
    apply: ApplyFact?,
    forwarding: ForwardingFlags,
    draft: BindingDraftSelection,
    discard: DiscardChangesDialogState,
    words: L10n
) -> BindingEditorPageState {
    let destinations = bindableConnections(paired).map { pc in
        DraftDestinationOption(id: pc.id, name: connectionTitle(pc), selected: pc.id == draft.destinationId, online: isBindable(pc.state))
    }
    let selectedPc = paired.first { $0.id == draft.destinationId }
    let rememberedHint = (draft.remembered == draft.emulateAs ? selectedPc : nil).map { words.lastUsedOn(connectionTitle($0)) }
    let forThisPad = apply?.slotId == controller.id ? apply : nil
    let errorBanner = bindingApplyError(forThisPad?.progress, words: words)
    return BindingEditorPageState(
        title: words.configureBinding,
        controllerName: controllerName(controller, words: words),
        destinationTitle: words.destination,
        destinations: destinations,
        findPCTitle: words.findAPC,
        emulateTitle: words.setupEmulateAs,
        emulateAs: draft.emulateAs,
        emulateOptions: EmulatedPad.allCases.map { EmulateOption(pad: $0, name: emulatedPadName($0, words: words)) },
        rememberedHint: rememberedHint,
        capabilitiesTitle: words.capabilitiesSection,
        capabilities: capabilityMatrixRows(
            controller: controller,
            emulateAs: draft.emulateAs,
            destination: selectedPc,
            forwarding: forwarding,
            words: words
        ),
        applyTitle: words.apply,
        canApply: draft.destinationId != nil && !isApplying(forThisPad?.progress),
        hasChanges: draft.destinationId != controller.destination?.id || draft.emulateAs != controller.emulateAs,
        applying: isApplying(forThisPad?.progress),
        applyingTitle: words.applyingBinding,
        appliedDone: forThisPad?.progress == .done,
        appliedToast: words.bindingApplied,
        cancelTitle: words.cancel,
        errorBanner: errorBanner,
        discardDialog: discard,
        goneMessage: nil
    )
}

private func isApplying(_ progress: ApplyProgress?) -> Bool {
    if case .running = progress {
        return true
    }
    return false
}

private func bindingApplyError(_ progress: ApplyProgress?, words: L10n) -> String? {
    if case let .failed(failure) = progress {
        return applyFailureText(failure, words: words)
    }
    return nil
}

/// Evaluates the F1–F3 capability matrix over all iOS-applicable features (D-66, D-70).
func capabilityMatrixRows(
    controller: ControllerFact,
    emulateAs: EmulatedPad,
    destination: ConnectionFact?,
    forwarding: ForwardingFlags = ForwardingFlags(),
    words: L10n = .app
) -> [CapabilityMatrixRow] {
    let inputs = capabilityInputs(controller: controller, emulateAs: emulateAs, destination: destination, forwarding: forwarding)
    let solved = Dictionary(uniqueKeysWithValues: solveCapabilities(inputs).map { ($0.feature, $0) })
    return CapFeature.iosFeatures.compactMap { feature in
        solved[feature].map { capabilityRow(row: $0, words: words) }
    }
}

private func capabilityInputs(
    controller: ControllerFact,
    emulateAs: EmulatedPad,
    destination: ConnectionFact?,
    forwarding: ForwardingFlags
) -> CapabilityInputs {
    let switches = Dictionary(uniqueKeysWithValues: controller.features.map { ($0.feature, $0.enabled) })
    let isDualSense = emulateAs == .dualSense || emulateAs == .dualSenseEdge
    let isPlayStation = isDualSense || emulateAs == .dualShock4
    let isMoonlight = destination?.kind == .moonlight
    let rumbleOk = destination?.features?.rumble ?? true
    var inputs = CapabilityInputs()
    inputs.padMotion = switches[.motion] != nil
    inputs.padTouchpad = switches[.touchpad] != nil || controller.trackpads != nil
    inputs.padRumble = switches[.rumble] != nil
    inputs.padLightbar = switches[.lightbar] != nil
    inputs.padTriggerEffects = switches[.triggerEffects] != nil
    inputs.padPlayerLeds = switches[.playerLeds] != nil
    inputs.padExtendedButtons = controller.family == .xbox || controller.family == .dualSense
    inputs.typeResolved = true
    inputs.typeMotion = isPlayStation || emulateAs == .switchPro
    inputs.typeTouchpad = isPlayStation
    inputs.typeRumble = true
    inputs.typeLightbar = isPlayStation
    inputs.typeTriggerEffects = isDualSense
    inputs.typePlayerLeds = isDualSense || emulateAs == .switchPro
    inputs.typeExtendedButtons = emulateAs == .dualSenseEdge
    inputs.hostResolved = destination != nil
    inputs.hostMouseControl = destination?.mouseControlGranted ?? false
    inputs.hostRumble = isMoonlight ? true : rumbleOk
    inputs.userMotionOn = forwarding.motion && (switches[.motion] ?? true)
    inputs.userRumbleOn = forwarding.rumble && (switches[.rumble] ?? true)
    inputs.userLightbarOn = forwarding.lightbar && (switches[.lightbar] ?? true)
    let padTouchOn = forwarding.touchpad && (switches[.touchpad] ?? (controller.trackpads?.pick != .off))
    inputs.userTouchpadPick = padTouchOn ? .pad : .off
    return inputs
}

private func capabilityRow(row: CapabilityRow, words: L10n) -> CapabilityMatrixRow {
    let title = capFeatureTitle(row.feature, words: words)
    switch row.verdict {
    case .available:
        return CapabilityMatrixRow(
            feature: row.feature,
            title: title,
            statusText: words.capabilityActive,
            detailText: nil,
            statusColor: DishTheme.success
        )
    case .off, .pending:
        return CapabilityMatrixRow(
            feature: row.feature,
            title: title,
            statusText: words.capabilityOff,
            detailText: nil,
            statusColor: DishTheme.muted
        )
    case .unavailable:
        return CapabilityMatrixRow(
            feature: row.feature,
            title: title,
            statusText: words.capabilityUnavailable,
            detailText: row.failingLayer.map { capLayerText($0, words: words) },
            statusColor: DishTheme.warning
        )
    }
}

private func capFeatureTitle(_ feature: CapFeature, words: L10n) -> String {
    switch feature {
    case .gamepad: words.gamepad
    case .triggers: words.clusterTriggers
    case .motion: words.setupMotion
    case .rumble: words.carriesRumble
    case .touchpad: words.carriesTouchpad
    case .mouse: words.mouse
    case .triggerEffects: words.adaptiveTriggers
    case .lightbar: words.lightBar
    case .playerLeds: words.playerLeds
    case .extendedButtons: words.extendedButtons
    case .mic, .speaker: words.carriesSpeaker
    }
}

private func capLayerText(_ layer: CapLayer, words: L10n) -> String {
    switch layer {
    case .input: words.capabilityPadLacks
    case .link: words.capabilityHostSinkLacks
    case .type: words.capabilityTypeLacks
    case .host: words.capabilityReceiverLacks
    }
}
