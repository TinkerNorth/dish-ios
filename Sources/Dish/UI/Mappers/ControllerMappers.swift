// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// The card at the head of the page: the pad, its link, family and battery.
struct ControllerStatusState: Equatable {
    let symbol: String
    let title: String
    let line: String
    let mark: StatusMark
}

/// Interactive destination choice card in unified `ControllerPage` (`Sends to`).
struct DraftDestinationOption: Equatable, Identifiable {
    let id: String
    let name: String
    let kindLabel: String
    let statusText: String
    let statusColor: Color
    let showsLiveLatency: Bool
    let mark: StatusMark
    let slotsText: String
    let selected: Bool
    let blocker: String?
    let selectable: Bool
}

/// Interactive Moonlight host controls shown inline when a Moonlight destination is selected.
struct MoonlightDestinationDraftState: Equatable {
    let hostId: String
    let statusLine: String?
    let app: AppPickerState?
    let actions: [MoonlightActionState]
    let pin: MoonlightPinCardState?
}

/// Selectable `Emulate as` card row option (Satellite / dish types) with optional `D-5` badge.
struct DraftEmulateOption: Equatable, Identifiable {
    let pad: EmulatedPad
    let name: String
    let selected: Bool
    let lastUsedBadge: String?

    var id: EmulatedPad {
        pad
    }
}

/// Selectable Moonlight `Emulate as` option row (Auto, Xbox, PlayStation, Nintendo).
struct DraftMoonlightEmulateOption: Equatable, Identifiable {
    let id: Int?
    let label: String
    let selected: Bool
}

/// N-14 dirty leave guard confirmation state.
struct DiscardChangesDialogState: Equatable {
    let title: String
    let message: String
    let keepEditing: String
    let discard: String
}

func discardChangesDialogState(words: L10n = .app) -> DiscardChangesDialogState {
    DiscardChangesDialogState(
        title: words.discardBindingChanges,
        message: words.discardBindingChangesBody,
        keepEditing: words.keepEditing,
        discard: words.discard
    )
}

/// N-14 / D-71 leave guard confirmation state for an in-progress Setup walk past Stage 1.
func leaveSetupDialogState(words: L10n = .app) -> DiscardChangesDialogState {
    DiscardChangesDialogState(
        title: words.leaveSetup,
        message: words.leaveSetupBody,
        keepEditing: words.stay,
        discard: words.leave
    )
}

func leaveGuardDialogState(for host: SheetHost, words: L10n = .app) -> DiscardChangesDialogState {
    switch host {
    case .tabs: discardChangesDialogState(words: words)
    case .setup: leaveSetupDialogState(words: words)
    }
}

func showsControllerBackGuard(_ shouldGuardLeave: Bool, tab: Tab, window: WindowFacts) -> Bool {
    shouldGuardLeave && tabLayout(tab, window: window) == .stack
}

/// One capability badge in the non-interactive `What reaches your game` flow (F1-F3, D-66, D-82).
struct CapabilityMatrixRow: Equatable, Identifiable {
    let feature: CapFeature
    let title: String
    let statusText: String
    let detailText: String?
    let statusColor: Color
    let fillColor: Color

    var id: CapFeature {
        feature
    }
}

/// What a controller offers besides its facts: its state-available actions, and
/// Unbind alone at the foot of its page.
struct ControllerOffers: Equatable {
    let strip: [RowActionItem<ControllerAction>]?
    let unbind: RowActionItem<ControllerAction>?
}

/// The apply status for a bound controller: spinner while running, text once ended,
/// and Try again when it failed.
struct ApplyRowState: Equatable {
    let text: String
    let color: Color
    let spinner: Bool
    let retry: String?
    let connectionId: String
}

/// `Emulate as`: Dish's selectable controller cards, or Moonlight's protocol cards
/// when the drafted destination is a Moonlight host.
struct ControllerEmulateState: Equatable {
    let title: String
    let emulateAs: EmulatedPad
    let options: [EmulateOption]
    let selectableOptions: [DraftEmulateOption]
    let host: MoonlightHostEmulateState?
    let hostSelectableOptions: [DraftMoonlightEmulateOption]?
}

/// Emulate as for a pad on a Moonlight host: Auto and the protocol's three
/// types, the one picked (nil for Auto) and the line under the picker.
struct MoonlightHostEmulateState: Equatable {
    let options: [MoonlightEmulateOption]
    let selection: Int?
    let detail: String
}

/// Controller rename dialog state (hidden for on-screen pad).
struct ControllerRenameState: Equatable {
    let title: String
    let currentName: String
    let placeholder: String
    let saveTitle: String
    let resetTitle: String
    let cancelTitle: String
}

/// D-71 streaming vs idle Unbind control state.
struct UnbindControlState: Hashable, Sendable {
    let title: String
    let isStreaming: Bool
    let confirmTitle: String
    let confirmMessage: String
    let confirmButton: String
    let cancelButton: String
    let toastMessage: String
    let undoTitle: String
    let previousConnectionId: String?
}

/// Unified single-page Controller & Binding screen state (D-82, D-70, D-71, D-5, M-2, N-14).
struct ControllerPadState: Equatable {
    let id: String
    let status: ControllerStatusState
    let rename: ControllerRenameState?
    let apply: ApplyRowState?
    let updating: String?
    let bindingTitle: String
    let destinationTitle: String
    let destinations: [DraftDestinationOption]
    let manageConnectionsTitle: String
    let customConnectionTitle: String?
    let bindingHint: String?
    let moonlightDestination: MoonlightDestinationDraftState?
    let emulate: ControllerEmulateState
    let capabilitiesTitle: String
    let capabilities: [CapabilityMatrixRow]
    let thisControllerTitle: String
    let functions: ControllerFunctionsState?
    let footnote: String
    let deadZones: String?
    let benchTitle: String?
    let telemetry: ControllerTelemetryState?
    let record: ControllerRecordState?
    let unbind: RowActionItem<ControllerAction>?
    let unbindControl: UnbindControlState?
    let errorBanner: String?
    let tryAgainTitle: String
    let failedConnectionId: String?
    let footer: BindingDraftFooterState?
    let hasChanges: Bool
    let shouldGuardLeave: Bool
    let applying: Bool
    let applyingTitle: String
    let appliedDone: Bool
    let appliedToast: String
    let cancelTitle: String
    let discardDialog: DiscardChangesDialogState
}

enum ControllerContent: Equatable {
    case pad(ControllerPadState)
    case gone(message: String)
}

/// Unified controller page state (D-82).
struct ControllerPageState: Equatable {
    let title: String
    let subtitle: String
    let content: ControllerContent
    let shouldGuardLeave: Bool
    let discardDialog: DiscardChangesDialogState
}

struct UnifiedDraftInputs {
    let destinationId: String?
    let emulateAs: EmulatedPad
    let hostEmulateType: Int?
    let userEditedDraft: Bool
    let rememberedEmulations: [String: EmulatedPad]
    let now: Date
}

private struct ControllerPadInputs {
    let controller: ControllerFact
    let paired: [ConnectionFact]
    let apply: ApplyFact?
    let pads: [PadDiagnostics]
    let port: DevicePort
    let forwarding: ForwardingFlags
    let strings: ControllerStrings
    let moonlight: MoonlightFacts
    let draft: UnifiedDraftInputs
}

func controllerPageState(
    controllers: [ControllerFact],
    paired: [ConnectionFact] = [],
    apply: ApplyFact? = nil,
    pads: [PadDiagnostics] = [],
    port: DevicePort = .usbC,
    forwarding: ForwardingFlags = ForwardingFlags(),
    strings: ControllerStrings = ControllerStrings(tables: [:]),
    moonlight: MoonlightFacts = MoonlightFacts(),
    id: String,
    draftDestinationId: String? = nil,
    draftEmulateAs: EmulatedPad? = nil,
    draftHostEmulateType: Int? = nil,
    hasDraftOverride: Bool = false,
    userEditedDraft: Bool = false,
    rememberedEmulations: [String: EmulatedPad] = [:],
    now: Date = Date(),
    words: L10n = .app
) -> ControllerPageState {
    DishSignpost.interval("Mapper.controllerPageState") {
        guard let controller = controllers.first(where: { $0.id == id }) else {
            return goneControllerState(id: id, words: words)
        }
        let boundOverride = controller.hostEmulation.flatMap { $0.isOverride ? $0.type : nil }
        let draft = UnifiedDraftInputs(
            destinationId: hasDraftOverride ? draftDestinationId : controller.destination?.id,
            emulateAs: hasDraftOverride ? (draftEmulateAs ?? controller.emulateAs) : controller.emulateAs,
            hostEmulateType: hasDraftOverride ? draftHostEmulateType : boundOverride,
            userEditedDraft: userEditedDraft,
            rememberedEmulations: rememberedEmulations,
            now: now
        )
        let pad = controllerPadState(
            inputs: ControllerPadInputs(
                controller: controller,
                paired: paired,
                apply: apply,
                pads: pads,
                port: port,
                forwarding: forwarding,
                strings: strings,
                moonlight: moonlight,
                draft: draft
            ),
            words: words
        )
        return ControllerPageState(
            title: controllerName(controller, words: words),
            subtitle: controllerSubtitle(controller, port: port, words: words),
            content: .pad(pad),
            shouldGuardLeave: pad.shouldGuardLeave,
            discardDialog: pad.discardDialog
        )
    }
}

private func goneControllerState(id: String, words: L10n) -> ControllerPageState {
    ControllerPageState(
        title: pageTitle(.controller(id: id), words: words),
        subtitle: "",
        content: .gone(message: words.controllerGone),
        shouldGuardLeave: false,
        discardDialog: discardChangesDialogState(words: words)
    )
}

private func controllerPadState(inputs: ControllerPadInputs, words: L10n) -> ControllerPadState {
    let controller = inputs.controller
    let destinations = draftDestinationOptions(
        controller: controller,
        paired: inputs.paired,
        selectedId: inputs.draft.destinationId,
        now: inputs.draft.now,
        words: words
    )
    let selectedPc = inputs.paired.first { $0.id == inputs.draft.destinationId }
    let draftMeta = buildDraftMeta(inputs: inputs, destinations: destinations, selectedPc: selectedPc, words: words)
    let binding = buildBindingPresentation(inputs: inputs, selectedPc: selectedPc, words: words)
    return assemblePadState(
        inputs: inputs,
        destinations: destinations,
        binding: binding,
        meta: draftMeta,
        words: words
    )
}

private func assemblePadState(
    inputs: ControllerPadInputs,
    destinations: [DraftDestinationOption],
    binding: BindingPresentation,
    meta: DraftMeta,
    words: L10n
) -> ControllerPadState {
    let controller = inputs.controller
    return ControllerPadState(
        id: controller.id,
        status: ControllerStatusState(
            symbol: controllerSymbol(controller.link),
            title: controllerName(controller, words: words),
            line: statusLine(controller, port: inputs.port, words: words),
            mark: destinationMark(controller.destination?.health)
        ),
        rename: controllerRenameState(controller, words: words),
        apply: applyRowState(inputs.apply, slotId: controller.id, words: words),
        updating: updatingLine(controller, words: words),
        bindingTitle: words.binding,
        destinationTitle: words.sendsTo,
        destinations: destinations,
        manageConnectionsTitle: words.manageConnections,
        customConnectionTitle: destinations.isEmpty ? words.customConnection : nil,
        bindingHint: destinations.isEmpty ? words.pairAPCToBind : nil,
        moonlightDestination: binding.moonlightDestination,
        emulate: binding.emulate,
        capabilitiesTitle: words.whatReachesYourGame,
        capabilities: binding.capabilities,
        thisControllerTitle: words.thisController,
        functions: controllerFunctionsSection(controller, forwarding: inputs.forwarding, words: words),
        footnote: words.noPadAudio,
        deadZones: hasDeadZones(controller.link) ? words.deadZones : nil,
        benchTitle: hasBenchTests(controller) ? words.controllerTests : nil,
        telemetry: telemetryState(controller, readings: inputs.pads, words: words),
        record: controllerRecordState(controller, strings: inputs.strings, words: words),
        unbind: controllerOffers(controllerRowActions(controller, paired: inputs.paired, words: words)).unbind,
        unbindControl: controllerUnbindControl(controller, words: words),
        errorBanner: meta.failedInfo?.message,
        tryAgainTitle: words.tryAgain,
        failedConnectionId: meta.failedInfo?.connectionId,
        footer: meta.footer,
        hasChanges: meta.hasChanges,
        shouldGuardLeave: meta.shouldGuardLeave,
        applying: meta.runningApply,
        applyingTitle: words.applyingBinding,
        appliedDone: meta.appliedDone,
        appliedToast: words.bindingApplied,
        cancelTitle: words.cancel,
        discardDialog: meta.discard
    )
}

private struct BindingPresentation {
    let moonlightDestination: MoonlightDestinationDraftState?
    let emulate: ControllerEmulateState
    let capabilities: [CapabilityMatrixRow]
}

private func buildBindingPresentation(
    inputs: ControllerPadInputs,
    selectedPc: ConnectionFact?,
    words: L10n
) -> BindingPresentation {
    let controller = inputs.controller
    let effectiveCapPad = resolvedEmulatedPadForCapabilities(
        controller: controller,
        emulateAs: inputs.draft.emulateAs,
        selectedPc: selectedPc,
        hostEmulateType: inputs.draft.hostEmulateType
    )
    let rememberedForSelected = selectedPc.flatMap { inputs.draft.rememberedEmulations[$0.id] }
    let rememberedBadge = selectedPc.map { words.lastUsedOn(connectionTitle($0)) }
    return BindingPresentation(
        moonlightDestination: selectedPc.flatMap { moonlightDraftState(host: $0, moonlight: inputs.moonlight, words: words) },
        emulate: controllerEmulateState(
            controller: controller,
            selectedPc: selectedPc,
            draft: inputs.draft,
            rememberedPad: rememberedForSelected,
            rememberedBadge: rememberedBadge,
            words: words
        ),
        capabilities: capabilityMatrixRows(
            controller: controller,
            emulateAs: effectiveCapPad,
            destination: selectedPc,
            forwarding: inputs.forwarding,
            words: words
        )
    )
}

private struct DraftMeta {
    let runningApply: Bool
    let appliedDone: Bool
    let failedInfo: FailedApplyInfo?
    let hasChanges: Bool
    let shouldGuardLeave: Bool
    let footer: BindingDraftFooterState?
    let discard: DiscardChangesDialogState
}

private func buildDraftMeta(
    inputs: ControllerPadInputs,
    destinations: [DraftDestinationOption],
    selectedPc: ConnectionFact?,
    words: L10n
) -> DraftMeta {
    let controller = inputs.controller
    let forThisPad = inputs.apply?.slotId == controller.id ? inputs.apply : nil
    let runningApply = isApplying(forThisPad?.progress)
    let isUnbound = controller.destination == nil
    let hasChanges = draftHasChanges(controller: controller, selectedPc: selectedPc, draft: inputs.draft)
    let shouldGuardLeave = hasChanges && (!isUnbound || inputs.draft.userEditedDraft)
    let canApplyDestination = destinations.first { $0.id == inputs.draft.destinationId }?.selectable == true
    let footer: BindingDraftFooterState? = (isUnbound || hasChanges)
        ? BindingDraftFooterState(
            discardTitle: shouldGuardLeave ? words.discard : nil,
            applyTitle: isUnbound ? words.setupBind : words.apply,
            canApply: canApplyDestination && !runningApply,
            applying: runningApply
        )
        : nil
    return DraftMeta(
        runningApply: runningApply,
        appliedDone: forThisPad?.progress == .done,
        failedInfo: failedApplyInfo(forThisPad, words: words),
        hasChanges: hasChanges,
        shouldGuardLeave: shouldGuardLeave,
        footer: footer,
        discard: discardChangesDialogState(words: words)
    )
}

private struct FailedApplyInfo {
    let connectionId: String
    let message: String
}

private func isApplying(_ progress: ApplyProgress?) -> Bool {
    if case .running = progress {
        return true
    }
    return false
}

private func failedApplyInfo(_ apply: ApplyFact?, words: L10n) -> FailedApplyInfo? {
    guard let apply, case let .failed(failure) = apply.progress else { return nil }
    return FailedApplyInfo(connectionId: apply.connectionId, message: applyFailureText(failure, words: words))
}
