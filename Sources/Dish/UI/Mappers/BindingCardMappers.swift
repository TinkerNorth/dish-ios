// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Actions triggered from a `BindingCardView` or its 3-group D-49 context menu.
enum BindingAction: Hashable, Sendable {
    case openBinding(slotId: String)
    case openGamepad
    case openTouchpad(slotId: String)
    case pair(serverId: String)
    case reconnect(connectionId: String)
    case tryAgain(slotId: String, connectionId: String)
    case unbind(slotId: String)
    case unbindIdle(slotId: String, control: UnbindControlState)
}

private struct BindingMenuItem {
    let title: String
    let action: BindingAction
}

/// Empty binding card (`B0`) shown when all three Home inventories are empty.
struct EmptyBindingCardState: Equatable {
    let symbol: String
    let title: String
    let body: String
    let addTitle: String
}

/// Home route with live directions, isolated rates and a single visible editor action.
struct BindingCardState: Equatable, Identifiable {
    let id: String
    let symbol: String
    let name: String
    let destinationId: String
    let destinationName: String
    let battery: String?
    let batteryColor: Color
    let mark: StatusMark
    let statusText: String
    let statusColor: Color
    let features: BindingFeatures
    let rateKind: BindingRateKind
    let detailColor: Color
    let emulateLabel: String
    let emulateValue: String
    let slotLabel: String
    let slotValue: String
    let slotColor: Color
    let ratesLabel: String
    let ratesValue: String
    let isLiveStreaming: Bool
    let editTitle: String
    let editPage: Page
    let actions: RowActionsState<BindingAction>
    let unbind: UnbindControlState
}

func emptyBindingCardState(words: L10n = .app) -> EmptyBindingCardState {
    EmptyBindingCardState(
        symbol: DishSymbol.link,
        title: words.noActiveBindings,
        body: words.noActiveBindingsBody,
        addTitle: words.addABinding
    )
}

/// A refusal can outlive the slot it released, but a completed apply needs
/// a binding and cancellation has already restored the original route.
func bindingApply(_ apply: ApplyFact?, slotId: String, destinationId: String?) -> ApplyFact? {
    guard let apply, apply.slotId == slotId else { return nil }
    if let destinationId, apply.connectionId != destinationId {
        return nil
    }
    switch apply.progress {
    case .idle, .failed(.cancelled): return nil
    case .done: return destinationId == nil ? nil : apply
    case .running, .failed: return apply
    }
}

/// A bound controller or a pending or failed attempt to bind one.
func bindingCardState(
    _ controller: ControllerFact,
    apply: ApplyFact? = nil,
    paired: [ConnectionFact] = [],
    pads: [PadDiagnostics] = [],
    forwarding: ForwardingFlags = ForwardingFlags(),
    words: L10n = .app
) -> BindingCardState? {
    let matchingApply = bindingApply(apply, slotId: controller.id, destinationId: controller.destination?.id)
    guard let destinationId = controller.destination?.id ?? matchingApply?.connectionId else { return nil }
    let pc = paired.first { $0.id == destinationId }
    let destinationName = controller.destination?.name ?? pc.map(connectionTitle) ?? destinationId
    let full = isDestinationFull(controller: controller, pc: pc)
    let status = bindingStatusSummary(controller: controller, apply: matchingApply, pc: pc, isFull: full, words: words)
    let slot = bindingSlotSummary(controller: controller, pc: pc, isFull: full, isLive: status.isLive, words: words)
    let rates = bindingRatesSummary(controller: controller, pc: pc, pads: pads, isLive: status.isLive, words: words)
    let primary = bindingMenuAction(controller: controller, apply: matchingApply, isFull: full, isLive: status.isLive, words: words)
    let preselected = controller.destination == nil ? destinationId : nil
    let features = bindingFeatures(
        controller,
        pc: pc,
        live: status.isLive,
        destination: destinationName,
        forwarding: forwarding,
        words: words
    )
    return BindingCardState(
        id: controller.id,
        symbol: bindingControllerSymbol(controller.link),
        name: bindingControllerName(controller, words: words),
        destinationId: destinationId,
        destinationName: destinationName,
        battery: controller.batteryPercent.map(words.batteryPercent),
        batteryColor: bindingBatteryColor(controller.batteryPercent),
        mark: status.mark,
        statusText: status.text,
        statusColor: status.color,
        features: features,
        rateKind: bindingRateKind(controller),
        detailColor: status.isLive ? DishTheme.onSurface : DishTheme.muted,
        emulateLabel: words.setupEmulateAs,
        emulateValue: bindingEmulateValue(controller, pc: pc, words: words),
        slotLabel: words.slotLabel,
        slotValue: slot.text,
        slotColor: slot.color,
        ratesLabel: words.rates,
        ratesValue: rates,
        isLiveStreaming: status.isLive,
        editTitle: words.editBinding,
        editPage: .editBinding(controllerId: controller.id, preselectedPcId: preselected),
        actions: bindingContextMenu(controller: controller, fix: status.fix, primary: primary, words: words),
        unbind: bindingUnbindControl(controller, destinationId: destinationId, isStreaming: status.isLive, words: words)
    )
}

// MARK: - Worst-first status (binding-card.json, D-66 iOS honest)

private struct BindingStatusResult {
    let mark: StatusMark
    let text: String
    let color: Color
    let fix: BindingMenuItem?
    let isLive: Bool
}

private func bindingStatusSummary(
    controller: ControllerFact,
    apply: ApplyFact?,
    pc: ConnectionFact?,
    isFull: Bool,
    words: L10n
) -> BindingStatusResult {
    if !controller.supported {
        return BindingStatusResult(mark: .cross(DishTheme.error), text: words.cantBeRead, color: DishTheme.error, fix: nil, isLive: false)
    }
    if let apply, case .failed = apply.progress {
        return BindingStatusResult(
            mark: .cross(DishTheme.error),
            text: words.couldntApply,
            color: DishTheme.error,
            fix: nil,
            isLive: false
        )
    }
    if let pc, pc.state == .needsPairing {
        let fix = BindingMenuItem(title: words.pair, action: .pair(serverId: pc.id))
        return BindingStatusResult(
            mark: .triangle(DishTheme.warning),
            text: words.setupNeedsPairing,
            color: DishTheme.warning,
            fix: fix,
            isLive: false
        )
    }
    if isStoppedResponding(controller: controller, pc: pc), let destId = nonEmptyDestinationId(controller: controller, pc: pc) {
        let fix = BindingMenuItem(title: words.reconnect, action: .reconnect(connectionId: destId))
        return BindingStatusResult(
            mark: .triangle(DishTheme.warning),
            text: words.stoppedResponding,
            color: DishTheme.warning,
            fix: fix,
            isLive: false
        )
    }
    if isFull {
        return BindingStatusResult(
            mark: .triangle(DishTheme.warning),
            text: words.noFreeSlot,
            color: DishTheme.warning,
            fix: nil,
            isLive: false
        )
    }
    if let problem = liveFeatureProblemStatus(controller: controller, pc: pc, words: words) {
        return problem
    }
    return bindingLinkStatus(controller: controller, apply: apply, words: words)
}

private func bindingLinkStatus(
    controller: ControllerFact,
    apply: ApplyFact?,
    words: L10n
) -> BindingStatusResult {
    let applyRunning = if let apply, case .running = apply.progress {
        true
    } else {
        false
    }
    if applyRunning || controller.destination?.updating == true || controller.destination?.health == .connecting {
        return BindingStatusResult(
            mark: .busy,
            text: words.checking,
            color: DishTheme.muted,
            fix: nil,
            isLive: false
        )
    }
    if !controller.connected {
        return BindingStatusResult(
            mark: .ring(DishTheme.muted),
            text: words.waitingForController,
            color: DishTheme.muted,
            fix: nil,
            isLive: false
        )
    }
    if controller.destination?.health == .online {
        return BindingStatusResult(
            mark: .dot(DishTheme.success),
            text: words.streaming,
            color: DishTheme.success,
            fix: nil,
            isLive: true
        )
    }
    return BindingStatusResult(
        mark: .ring(DishTheme.muted),
        text: words.waitingForPC,
        color: DishTheme.muted,
        fix: nil,
        isLive: false
    )
}

private func liveFeatureProblemStatus(
    controller: ControllerFact,
    pc: ConnectionFact?,
    words: L10n
) -> BindingStatusResult? {
    guard controller.connected, controller.destination?.health == .online else { return nil }
    var problems = 0
    var hasMotionStopped = false
    if let status = controller.motion.status, !status.sinkSupportedForType || !status.backendOk {
        problems += 1
        hasMotionStopped = true
    }
    let hasMouseOff = pc?.mouseControlDenyReason != nil
    if hasMouseOff {
        problems += 1
    }
    guard problems > 0 else { return nil }
    if problems >= 2 {
        let fix = BindingMenuItem(title: words.seeAll, action: .openBinding(slotId: controller.id))
        return BindingStatusResult(
            mark: .triangle(DishTheme.warning),
            text: words.problemsCount(problems),
            color: DishTheme.warning,
            fix: fix,
            isLive: true
        )
    }
    if hasMotionStopped {
        let fix = BindingMenuItem(title: words.seeWhy, action: .openBinding(slotId: controller.id))
        return BindingStatusResult(
            mark: .triangle(DishTheme.warning),
            text: words.motionStopped,
            color: DishTheme.warning,
            fix: fix,
            isLive: true
        )
    }
    return BindingStatusResult(
        mark: .triangle(DishTheme.warning),
        text: words.mouseControlIsOff,
        color: DishTheme.warning,
        fix: nil,
        isLive: true
    )
}

private func isStoppedResponding(controller: ControllerFact, pc: ConnectionFact?) -> Bool {
    guard controller.connected, controller.destination?.health == .lost, let pc else { return false }
    if case .unsteady = pc.state {
        return true
    }
    return pc.notice != nil
}

private func nonEmptyDestinationId(controller: ControllerFact, pc: ConnectionFact?) -> String? {
    let raw = controller.destination?.id ?? pc?.id ?? ""
    return raw.isEmpty ? nil : raw
}

private func isDestinationFull(controller: ControllerFact, pc: ConnectionFact?) -> Bool {
    guard let pc, case .online = pc.state, !pc.boundControllerIds.contains(controller.id) else { return false }
    return pc.boundControllerIds.count + pc.otherSlots >= pc.maxControllers
}

// MARK: - Facts (Emulate as, Slot, Rates)

private func bindingEmulateValue(_ controller: ControllerFact, pc: ConnectionFact?, words: L10n) -> String {
    if pc?.kind == .moonlight, let host = controller.hostEmulation {
        let raw = UInt8(truncatingIfNeeded: host.type)
        if raw == MoonlightControllerType.auto {
            return words.moonlightAuto
        }
        return moonlightTypeName(raw, words: words)
    }
    return emulatedPadName(controller.emulateAs, words: words)
}

private func bindingSlotSummary(
    controller: ControllerFact,
    pc: ConnectionFact?,
    isFull: Bool,
    isLive: Bool,
    words: L10n
) -> (text: String, color: Color) {
    if isFull, let pc {
        let used = pc.boundControllerIds.count + pc.otherSlots
        return (words.pcFullOf(used, pc.maxControllers), DishTheme.warning)
    }
    if isLive, let pc, let index = pc.boundControllerIds.firstIndex(of: controller.id) {
        return (words.countOf(index + 1, pc.maxControllers), DishTheme.onSurface)
    }
    return (words.waiting, DishTheme.muted)
}

private func bindingRatesSummary(
    controller: ControllerFact,
    pc: ConnectionFact?,
    pads: [PadDiagnostics],
    isLive: Bool,
    words: L10n
) -> String {
    guard isLive else { return words.paused }
    let rates = pads.first { $0.controller.id == controller.id }?.rates
    let latencyMs: Int? = if let pc, case let .online(ms, _) = pc.state, ms > 0 {
        ms
    } else {
        nil
    }
    return bindingRates(bindingRateKind(controller), rates, latencyMs: latencyMs, words: words).text
}

// MARK: - Binding menu

private func bindingMenuAction(
    controller: ControllerFact,
    apply: ApplyFact?,
    isFull: Bool,
    isLive: Bool,
    words: L10n
) -> BindingMenuItem? {
    guard controller.supported else { return nil }
    if let apply, case .failed = apply.progress {
        return BindingMenuItem(
            title: words.tryAgain,
            action: .tryAgain(slotId: controller.id, connectionId: apply.connectionId)
        )
    }
    if isFull {
        return BindingMenuItem(
            title: words.bindElsewhere,
            action: .openBinding(slotId: controller.id)
        )
    }
    if opensGamepad(controller) {
        return BindingMenuItem(
            title: words.openGamepad,
            action: .openGamepad
        )
    }
    if isLive, controller.surfaces.contains(.touchpad) {
        return BindingMenuItem(
            title: words.openTouchpad,
            action: .openTouchpad(slotId: controller.id)
        )
    }
    return nil
}

private func bindingContextMenu(
    controller: ControllerFact,
    fix: BindingMenuItem?,
    primary: BindingMenuItem?,
    words: L10n
) -> RowActionsState<BindingAction> {
    let openAction = BindingAction.openBinding(slotId: controller.id)
    let openItem = RowActionItem(action: openAction, title: words.open, symbol: RowActionSymbol.openDetail, destructive: false)
    var middle: [RowActionItem<BindingAction>] = []
    if let fix, fix.action != openAction {
        middle.append(RowActionItem(action: fix.action, title: fix.title, symbol: fixSymbol(fix.action), destructive: false))
    }
    if let primary {
        middle.append(RowActionItem(action: primary.action, title: primary.title, symbol: fixSymbol(primary.action), destructive: false))
    }
    if primary?.action != openAction {
        middle.append(RowActionItem(action: openAction, title: words.editBinding, symbol: DishSymbol.arrange, destructive: false))
    }
    let unbind = RowActionItem(
        action: BindingAction.unbind(slotId: controller.id),
        title: words.unbind,
        symbol: RowActionSymbol.unbind,
        destructive: true
    )
    return RowActionsState(open: [openItem], actions: middle, destructive: [unbind])
}

private func fixSymbol(_ action: BindingAction) -> String {
    switch action {
    case .pair: RowActionSymbol.pair
    case .reconnect, .tryAgain: RowActionSymbol.connect
    case .openGamepad: "gamecontroller.fill"
    case .openTouchpad: playScreenSymbol(.touchpad)
    case .openBinding, .unbind, .unbindIdle: DishSymbol.arrange
    }
}

private func bindingUnbindControl(
    _: ControllerFact,
    destinationId: String,
    isStreaming: Bool,
    words: L10n
) -> UnbindControlState {
    UnbindControlState(
        title: words.unbind,
        isStreaming: isStreaming,
        confirmTitle: words.stopStreamingAndUnbind,
        confirmMessage: words.stopStreamingAndUnbindBody,
        confirmButton: words.unbind,
        cancelButton: words.cancel,
        toastMessage: words.controllerUnbound,
        undoTitle: words.undo,
        previousConnectionId: destinationId
    )
}

private func bindingControllerName(_ controller: ControllerFact, words: L10n) -> String {
    controllerCardName(controller, words: words)
}

private func bindingControllerSymbol(_ link: ControllerLink) -> String {
    link == .onScreen ? "iphone" : "gamecontroller.fill"
}

private func bindingBatteryColor(_ percent: Int?) -> Color {
    percent.map { $0 <= 15 } == true ? DishTheme.error : DishTheme.muted
}
