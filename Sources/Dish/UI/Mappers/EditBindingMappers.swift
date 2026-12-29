// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Live play button shown on `EditBindingPage` while the binding is active
/// (`Open gamepad` on on-screen controller, `Open touchpad` on lent touchpad).
struct EditBindingPlayAction: Equatable, Identifiable {
    let id: String
    let title: String
    let symbol: String
    let screen: PlayScreen
}

/// Live binding status summary shown on `EditBindingPage` when bound.
struct EditBindingLiveState: Equatable {
    let mark: StatusMark
    let statusText: String
    let statusColor: Color
    let playActions: [EditBindingPlayAction]
    let features: BindingFeatures?
}

/// Dedicated Draft + Apply binding editor state (`EditBindingPage`, D-88):
/// controller summary + `Controller settings ›`, live play actions, Destination
/// picker, Emulate as (`D-5`), What reaches your game (`F1`–`F3`, D-66), and
/// pinned Draft footer (`Cancel`/`Discard`, `Unbind`, `Bind`/`Apply`) with `N-14`.
/// Contains ZERO immediate-apply hardware toggles.
struct EditBindingDraftState: Equatable {
    let controllerId: String
    let status: ControllerStatusState
    let controllerSettingsTitle: String
    let live: EditBindingLiveState?
    let errorBanner: String?
    let tryAgainTitle: String
    let failedConnectionId: String?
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
    let unbindControl: UnbindControlState?
    let footer: BindingDraftFooterState
    let hasChanges: Bool
    let shouldGuardLeave: Bool
    let applying: Bool
    let applyingTitle: String
    let appliedDone: Bool
    let appliedToast: String
    let cancelTitle: String
    let discardDialog: DiscardChangesDialogState
}

enum EditBindingContent: Equatable {
    case draft(EditBindingDraftState)
    case gone(message: String)
}

struct EditBindingPageState: Equatable {
    let title: String
    let subtitle: String
    let content: EditBindingContent
    let shouldGuardLeave: Bool
    let hidesTabBar: Bool
    let discardDialog: DiscardChangesDialogState
}

private struct EditBindingInputs {
    let controller: ControllerFact
    let paired: [ConnectionFact]
    let apply: ApplyFact?
    let port: DevicePort
    let forwarding: ForwardingFlags
    let moonlight: MoonlightFacts
    let draft: UnifiedDraftInputs
}

func editBindingPageState(
    controllers: [ControllerFact],
    paired: [ConnectionFact] = [],
    apply: ApplyFact? = nil,
    port: DevicePort = .usbC,
    forwarding: ForwardingFlags = ForwardingFlags(),
    moonlight: MoonlightFacts = MoonlightFacts(),
    controllerId: String,
    draftDestinationId: String? = nil,
    draftEmulateAs: EmulatedPad? = nil,
    draftHostEmulateType: Int? = nil,
    hasDraftOverride: Bool = false,
    userEditedDraft: Bool = false,
    rememberedEmulations: [String: EmulatedPad] = [:],
    isCompactHeight: Bool = false,
    now: Date = Date(),
    words: L10n = .app
) -> EditBindingPageState {
    DishSignpost.interval("Mapper.editBindingPageState") {
        guard let controller = controllers.first(where: { $0.id == controllerId && $0.supported }) else {
            return EditBindingPageState(
                title: words.editBinding,
                subtitle: "",
                content: .gone(message: words.controllerGone),
                shouldGuardLeave: false,
                hidesTabBar: isCompactHeight,
                discardDialog: discardChangesDialogState(words: words)
            )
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
        let draftApply = draft.destinationId.flatMap { bindingApply(apply, slotId: controllerId, destinationId: $0) }
        let inputs = EditBindingInputs(
            controller: controller,
            paired: paired,
            apply: draftApply,
            port: port,
            forwarding: forwarding,
            moonlight: moonlight,
            draft: draft
        )
        let draftState = buildEditBindingDraftState(inputs: inputs, words: words)
        return EditBindingPageState(
            title: words.editBinding,
            subtitle: editBindingControllerName(controller, words: words),
            content: .draft(draftState),
            shouldGuardLeave: draftState.shouldGuardLeave,
            hidesTabBar: isCompactHeight,
            discardDialog: draftState.discardDialog
        )
    }
}

private func buildEditBindingDraftState(inputs: EditBindingInputs, words: L10n) -> EditBindingDraftState {
    let controller = inputs.controller
    let destinations = draftDestinationOptions(
        controller: controller,
        paired: inputs.paired,
        selectedId: inputs.draft.destinationId,
        now: inputs.draft.now,
        words: words
    )
    let selectedPc = inputs.paired.first { $0.id == inputs.draft.destinationId }
    let presentation = buildEditBindingPresentation(inputs: inputs, selectedPc: selectedPc, words: words)
    let meta = buildEditDraftMeta(inputs: inputs, destinations: destinations, selectedPc: selectedPc, words: words)
    let status = editBindingStatus(controller, port: inputs.port, words: words)
    return EditBindingDraftState(
        controllerId: controller.id,
        status: status,
        controllerSettingsTitle: words.controllerSettings,
        live: editBindingLiveState(inputs: inputs, words: words),
        errorBanner: meta.failedMessage,
        tryAgainTitle: words.tryAgain,
        failedConnectionId: meta.failedConnectionId,
        updating: updatingLine(controller, words: words),
        bindingTitle: words.destination,
        destinationTitle: words.sendsTo,
        destinations: destinations,
        manageConnectionsTitle: words.manageConnections,
        customConnectionTitle: destinations.isEmpty ? words.customConnection : nil,
        bindingHint: destinations.isEmpty ? words.pairAPCToBind : nil,
        moonlightDestination: selectedPc.flatMap { moonlightDraftState(host: $0, moonlight: inputs.moonlight, words: words) },
        emulate: presentation.emulate,
        capabilitiesTitle: words.whatReachesYourGame,
        capabilities: presentation.capabilities,
        unbindControl: controllerUnbindControl(controller, words: words),
        footer: meta.footer,
        hasChanges: meta.hasChanges,
        shouldGuardLeave: meta.shouldGuardLeave,
        applying: meta.runningApply,
        applyingTitle: words.applyingBinding,
        appliedDone: meta.appliedDone,
        appliedToast: words.bindingApplied,
        cancelTitle: words.cancel,
        discardDialog: discardChangesDialogState(words: words)
    )
}

private func buildEditBindingPresentation(
    inputs: EditBindingInputs,
    selectedPc: ConnectionFact?,
    words: L10n
) -> (emulate: ControllerEmulateState, capabilities: [CapabilityMatrixRow]) {
    let controller = inputs.controller
    let effectiveCapPad = resolvedEmulatedPadForCapabilities(
        controller: controller,
        emulateAs: inputs.draft.emulateAs,
        selectedPc: selectedPc,
        hostEmulateType: inputs.draft.hostEmulateType
    )
    let rememberedForSelected = selectedPc.flatMap { inputs.draft.rememberedEmulations[$0.id] }
    let rememberedBadge = selectedPc.map { words.lastUsedOn(connectionTitle($0)) }
    let emulate = controllerEmulateState(
        controller: controller,
        selectedPc: selectedPc,
        draft: inputs.draft,
        rememberedPad: rememberedForSelected,
        rememberedBadge: rememberedBadge,
        words: words
    )
    let capabilities = capabilityMatrixRows(
        controller: controller,
        emulateAs: effectiveCapPad,
        destination: selectedPc,
        forwarding: inputs.forwarding,
        words: words
    )
    return (emulate, capabilities)
}

private struct EditDraftMeta {
    let runningApply: Bool
    let appliedDone: Bool
    let failedMessage: String?
    let failedConnectionId: String?
    let hasChanges: Bool
    let shouldGuardLeave: Bool
    let footer: BindingDraftFooterState
}

private func buildEditDraftMeta(
    inputs: EditBindingInputs,
    destinations: [DraftDestinationOption],
    selectedPc: ConnectionFact?,
    words: L10n
) -> EditDraftMeta {
    let controller = inputs.controller
    let runningApply = inputs.apply.map { applyInFlight($0.progress) } ?? false
    let failed: (String, String)? = if let apply = inputs.apply, case let .failed(reason) = apply.progress {
        (apply.connectionId, applyFailureText(reason, words: words))
    } else {
        nil
    }
    let isUnbound = controller.destination == nil
    let hasChanges = draftHasChanges(controller: controller, selectedPc: selectedPc, draft: inputs.draft)
    let shouldGuardLeave = hasChanges && (!isUnbound || inputs.draft.userEditedDraft)
    let canApplyDestination = destinations.first { $0.id == inputs.draft.destinationId }?.selectable == true
    let canApply = canApplyDestination && !runningApply && (isUnbound || hasChanges)
    let discardTitle = shouldGuardLeave ? words.discard : words.cancel
    let unbindTitle = isUnbound ? nil : words.unbind
    let footer = BindingDraftFooterState(
        discardTitle: discardTitle,
        unbindTitle: unbindTitle,
        applyTitle: isUnbound ? words.setupBind : words.apply,
        canApply: canApply,
        applying: runningApply
    )
    return EditDraftMeta(
        runningApply: runningApply,
        appliedDone: inputs.apply?.progress == .done,
        failedMessage: failed?.1,
        failedConnectionId: failed?.0,
        hasChanges: hasChanges,
        shouldGuardLeave: shouldGuardLeave,
        footer: footer
    )
}

private func editBindingLiveState(inputs: EditBindingInputs, words: L10n) -> EditBindingLiveState? {
    let controller = inputs.controller
    guard let card = bindingCardState(
        controller,
        apply: inputs.apply,
        paired: inputs.paired,
        forwarding: inputs.forwarding,
        words: words
    ) else { return nil }
    var playActions: [EditBindingPlayAction] = []
    if opensGamepad(controller) {
        playActions.append(EditBindingPlayAction(
            id: "gamepad",
            title: words.openGamepad,
            symbol: "gamecontroller.fill",
            screen: .gamepad
        ))
    }
    if card.isLiveStreaming, controller.surfaces.contains(.touchpad) {
        playActions.append(EditBindingPlayAction(
            id: "touchpad",
            title: words.openTouchpad,
            symbol: playScreenSymbol(.touchpad),
            screen: .touchpad
        ))
    }
    return EditBindingLiveState(
        mark: card.mark,
        statusText: card.statusText,
        statusColor: card.statusColor,
        playActions: playActions,
        features: card.isLiveStreaming ? card.features : nil
    )
}

private func editBindingStatus(_ controller: ControllerFact, port: DevicePort, words: L10n) -> ControllerStatusState {
    ControllerStatusState(
        symbol: controllerSymbol(controller.link),
        title: editBindingControllerName(controller, words: words),
        line: statusLine(controller, port: port, words: words),
        mark: controllerHardwareMark(controller)
    )
}

private func controllerHardwareMark(_ controller: ControllerFact) -> StatusMark {
    if !controller.supported {
        return .cross(DishTheme.error)
    }
    return controller.connected ? .ring(DishTheme.primary) : .ring(DishTheme.muted)
}

private func editBindingControllerName(_ controller: ControllerFact, words: L10n) -> String {
    if controller.link == .onScreen {
        return controller.name.isEmpty ? words.onScreenController : controller.name
    }
    return controller.name
}
