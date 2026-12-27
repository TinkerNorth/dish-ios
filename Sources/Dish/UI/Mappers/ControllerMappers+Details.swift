// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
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

// MARK: - Unified Binding Draft & Capability Helpers

func draftHasChanges(
    controller: ControllerFact,
    selectedPc: ConnectionFact?,
    draft: UnifiedDraftInputs
) -> Bool {
    if draft.destinationId != controller.destination?.id {
        return true
    }
    if selectedPc?.kind == .moonlight {
        let boundOverride = controller.hostEmulation.flatMap { $0.isOverride ? $0.type : nil }
        return draft.hostEmulateType != boundOverride
    }
    return draft.emulateAs != controller.emulateAs
}

func draftDestinationOptions(
    controller: ControllerFact,
    paired: [ConnectionFact],
    selectedId: String?,
    now: Date,
    words: L10n
) -> [DraftDestinationOption] {
    paired.map { pc in
        let status = pcCardStatus(pc, now: now, paired: true, words: words)
        let blocker = destinationBlocker(controller: controller, pc: pc, words: words)
        let usedSlots = pc.boundControllerIds.count + pc.otherSlots
        let kind = pc.kind == .moonlight ? words.moonlight : (pc.satelliteVersion.map(words.satelliteVersion) ?? words.setupSatellite)
        return DraftDestinationOption(
            id: pc.id,
            name: connectionTitle(pc),
            kindLabel: kind,
            statusText: status.text,
            statusColor: status.color,
            showsLiveLatency: pcShowsLiveLatency(pc),
            mark: status.mark,
            slotsText: words.countOf(usedSlots, pc.maxControllers),
            selected: pc.id == selectedId,
            blocker: blocker,
            selectable: blocker == nil
        )
    }
}

private func destinationBlocker(
    controller: ControllerFact,
    pc: ConnectionFact,
    words: L10n
) -> String? {
    if pc.state == .needsPairing {
        return words.pairBeforeBinding
    }
    if !pc.boundControllerIds.contains(controller.id),
       pc.boundControllerIds.count + pc.otherSlots >= pc.maxControllers
    {
        return words.noFreeSlots
    }
    return nil
}

func moonlightDraftState(
    host: ConnectionFact,
    moonlight: MoonlightFacts,
    words: L10n
) -> MoonlightDestinationDraftState? {
    guard host.kind == .moonlight else { return nil }
    let summary = moonlight.hosts.first { $0.id == host.id }
    let phase = moonlight.phases[host.id]
    let pairing = moonlight.pairingInFlight.contains(host.id)
    let title = connectionTitle(host)
    let statusLine = summary.flatMap { moonlightStatusLine($0, phase: phase, words: words) }
    let app = appPicker(host.id, host: title, facts: moonlight, words: words)
    let actions = summary.map { moonlightActions($0, phase: phase, host: title, enabled: !pairing, words: words) } ?? []
    let pin = pinCard(on: host.id, moonlight.pin, words: words)
    guard statusLine != nil || app != nil || !actions.isEmpty || pin != nil else { return nil }
    return MoonlightDestinationDraftState(hostId: host.id, statusLine: statusLine, app: app, actions: actions, pin: pin)
}

func controllerEmulateState(
    controller: ControllerFact,
    selectedPc: ConnectionFact?,
    draft: UnifiedDraftInputs,
    rememberedPad: EmulatedPad?,
    rememberedBadge: String?,
    words: L10n
) -> ControllerEmulateState {
    let options = EmulatedPad.allCases.map { EmulateOption(pad: $0, name: emulatedPadName($0, words: words)) }
    let selectableOptions = EmulatedPad.allCases.map { pad in
        DraftEmulateOption(
            pad: pad,
            name: emulatedPadName(pad, words: words),
            selected: pad == draft.emulateAs,
            lastUsedBadge: pad == rememberedPad ? rememberedBadge : nil
        )
    }
    let hostState = draftHostEmulateState(
        controller: controller,
        selectedPc: selectedPc,
        emulateAs: draft.emulateAs,
        hostSelection: draft.hostEmulateType,
        words: words
    )
    let hostOptions = hostState.map { host in
        host.options.map { opt in
            DraftMoonlightEmulateOption(id: opt.id, label: opt.label, selected: opt.id == host.selection)
        }
    }
    return ControllerEmulateState(
        title: words.setupEmulateAs,
        emulateAs: draft.emulateAs,
        options: options,
        selectableOptions: selectableOptions,
        host: hostState,
        hostSelectableOptions: hostOptions
    )
}

private func draftHostEmulateState(
    controller: ControllerFact,
    selectedPc: ConnectionFact?,
    emulateAs: EmulatedPad,
    hostSelection: Int?,
    words: L10n
) -> MoonlightHostEmulateState? {
    let isSelectedMoonlight = selectedPc?.kind == .moonlight
    let fallbackHostName = selectedPc.map(connectionTitle) ?? controller.destination?.name
    guard isSelectedMoonlight || (selectedPc == nil && controller.hostEmulation != nil),
          let hostName = fallbackHostName else
    {
        return nil
    }
    let hasMotion = controller.features.contains { $0.feature == .motion }
    let defaultType = controller.hostEmulation?.type ?? Int(moonlightProtocolType(emulateAs))
    let fact = HostEmulationFact(type: hostSelection ?? defaultType, isOverride: hostSelection != nil)
    return MoonlightHostEmulateState(
        options: moonlightEmulateOptions(words: words),
        selection: moonlightEmulateSelection(fact),
        detail: moonlightEmulateDetail(fact, hasMotion: hasMotion, host: hostName, words: words)
    )
}

func resolvedEmulatedPadForCapabilities(
    controller: ControllerFact,
    emulateAs: EmulatedPad,
    selectedPc: ConnectionFact?,
    hostEmulateType: Int?
) -> EmulatedPad {
    guard selectedPc?.kind == .moonlight else { return emulateAs }
    let hasMotion = controller.features.contains { $0.feature == .motion }
    let defaultType = controller.hostEmulation?.type ?? Int(moonlightProtocolType(emulateAs))
    let resolvedType = if let hostEmulateType {
        UInt8(truncatingIfNeeded: hostEmulateType)
    } else {
        MoonlightPadRules.resolveType(picked: UInt8(truncatingIfNeeded: defaultType), sourceHasMotion: hasMotion)
    }
    switch resolvedType {
    case MoonlightControllerType.xbox: return .xboxWireless
    case MoonlightControllerType.playStation: return .dualSense
    case MoonlightControllerType.nintendo: return .switchPro
    default: return emulateAs
    }
}

private func moonlightProtocolType(_ pad: EmulatedPad) -> UInt8 {
    switch pad {
    case .dualSense, .dualShock4, .dualSenseEdge: MoonlightControllerType.playStation
    case .xboxWireless: MoonlightControllerType.xbox
    case .switchPro: MoonlightControllerType.nintendo
    }
}

/// Evaluates the F1-F3 capability matrix over all iOS-applicable features (D-66, D-70).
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

func capabilityInputs(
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
    inputs.padTouchpad = switches[.touchpad] != nil || controller.trackpads != nil || controller.link == .onScreen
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
    inputs.userTouchpadPick = padTouchOn ? (controller.trackpads?.pick ?? .pad) : .off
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
            statusColor: DishTheme.success,
            fillColor: DishTheme.successFill
        )
    case .off, .pending:
        return CapabilityMatrixRow(
            feature: row.feature,
            title: title,
            statusText: words.capabilityOff,
            detailText: nil,
            statusColor: DishTheme.muted,
            fillColor: DishTheme.surfaceDim
        )
    case .unavailable:
        return CapabilityMatrixRow(
            feature: row.feature,
            title: title,
            statusText: words.capabilityUnavailable,
            detailText: row.failingLayer.map { capLayerText($0, words: words) },
            statusColor: DishTheme.warning,
            fillColor: DishTheme.warningFill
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
