// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// How long an apply waits for the satellite before it reads unreachable.
let applyBudgetSeconds: TimeInterval = 15.0

struct ApplyTarget: Equatable {
    let slotId: String
    let connectionId: String
}

/// Layer-3 non-`@Observable` coordinator owning pad-to-PC bindings: the atomic
/// apply state machine with its rollback and its `Ticker`-backed 15 s budget.
/// Every change it makes to the bindings is published through `PadRoutingCoordinator`.
@MainActor
package final class BindingApplyCoordinator {
    struct ApplyWatchState {
        var watchSlotId: String?
        var watchConnectionId: String?
        var rollback: ApplyRollback?
        var pendingRollback: ApplyRollback?
    }

    struct ApplyRun: Equatable {
        var target: ApplyTarget?
        var progress = ApplyProgress.idle
    }

    private let applyRun = StateSource<ApplyRun>(initial: ApplyRun())

    private let pads: ControllerStack
    private let network: NetworkStack
    private let routes: PadRoutingCoordinator
    private let applyBudgetTicker: any Ticker
    private var state = ApplyWatchState()
    private var hooks = Hooks()

    struct Hooks {
        var readPairedFacts: (@MainActor () -> [ConnectionFact])?
        var onRememberPhysical: (@MainActor (String) -> Void)?
        var onConnect: (@MainActor (String) -> Void)?
        var onStopReaching: (@MainActor (String) -> Void)?
        var onClientChangedSync: (@MainActor () -> Void)?
        var onCheckSetupBluetooth: (@MainActor () -> Void)?
    }

    package init(
        pads: ControllerStack,
        network: NetworkStack,
        routes: PadRoutingCoordinator,
        applyBudgetTicker: any Ticker
    ) {
        self.pads = pads
        self.network = network
        self.routes = routes
        self.applyBudgetTicker = applyBudgetTicker
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
    }

    var bindingProgress: ApplyProgress {
        applyRun.state.progress
    }

    private var applyTarget: ApplyTarget? {
        applyRun.state.target
    }

    private func setApplyTarget(_ target: ApplyTarget?) {
        applyRun.updateState { ApplyRun(target: target, progress: $0.progress) }
    }

    var isWatchingApplyForTesting: Bool {
        state.watchSlotId != nil
    }

    var hasApplyRollbackForTesting: Bool {
        state.rollback != nil
    }

    var applyFact: ApplyFact? {
        let run = applyRun.state
        guard let target = run.target, run.progress != .idle else { return nil }
        return ApplyFact(slotId: target.slotId, connectionId: target.connectionId, progress: run.progress)
    }

    var presentSlotIds: Set<String> {
        Set(pads.slots.filter(\.readable).map(\.id)).union([onScreenSlotId])
    }

    func bind(slotId: String, to connectionId: String) {
        let rollback = state.pendingRollback ?? captureRollback(slotId: slotId, targetConnectionId: connectionId)
        state.pendingRollback = nil
        setApplyTarget(ApplyTarget(slotId: slotId, connectionId: connectionId))
        guard let pad = bindablePad(slotId) else {
            state.rollback = nil
            return advanceApply(.padGone)
        }
        let path = applyPath(connectionId)
        endApplyWatch()
        let picked = pads.types.typeFor(slotId)
        let resolvedEmulation = picked ?? pad.family
        let bound = network.hub.bind(
            slotId: slotId,
            connectionId: connectionId,
            capabilities: pad.capabilities,
            emulateAs: resolvedEmulation,
            pick: picked
        )
        advanceApply(.started(path))
        guard bound else {
            state.rollback = nil
            return advanceApply(.hostRejected)
        }
        state.rollback = applyInFlight(bindingProgress) ? rollback : nil
        hooks.onRememberPhysical?(slotId)
        pads.perPcEmulation.remember(resolvedEmulation, slotId: slotId, connectionId: connectionId)
        if ConnectionHub.isMoonlight(connectionId) {
            network.moonlight.retrySessions(hostId: connectionId)
        }
        routes.refresh()
        follow(path, slotId: slotId, connectionId: connectionId)
    }

    func applyBindingDraft(
        slotId: String,
        connectionId: String,
        emulateAs: EmulatedPad,
        hostEmulateType: Int? = nil
    ) {
        guard let pad = bindablePad(slotId) else {
            setApplyTarget(ApplyTarget(slotId: slotId, connectionId: connectionId))
            state.rollback = nil
            advanceApply(.padGone)
            return
        }
        state.pendingRollback = captureRollback(slotId: slotId, targetConnectionId: connectionId)
        if emulateAs == pad.family {
            pads.types.clear(slotId)
        } else {
            pads.types.setType(emulateAs, for: slotId)
        }
        pads.perPcEmulation.remember(emulateAs, slotId: slotId, connectionId: connectionId)
        bind(slotId: slotId, to: connectionId)
        if ConnectionHub.isMoonlight(connectionId), network.hub.bindings[slotId] == connectionId {
            network.hub.setMoonlightEmulatedType(slotId: slotId, hostEmulateType)
            routes.refresh()
        }
    }

    func unbind(slotId: String) {
        if applyTarget?.slotId == slotId {
            clearRemovedBindingApply()
        }
        network.hub.unbind(slotId: slotId)
        routes.refresh()
    }

    func undoAutoBoundControllers(_ slotIds: [String]) {
        for slotId in slotIds {
            unbind(slotId: slotId)
        }
    }

    func autoBindPhysicalControllersIfUnbound(to pcId: String) -> [String] {
        let paired = hooks.readPairedFacts?() ?? []
        let remainingSlots: Int = if let pc = paired.first(where: { $0.id == pcId }) {
            max(0, pc.maxControllers - (pc.boundControllerIds.count + pc.otherSlots))
        } else {
            4
        }
        guard remainingSlots > 0 else { return [] }
        var newlyBound: [String] = []
        for slot in pads.slots where slot.readable && network.hub.bindings[slot.id] == nil {
            guard newlyBound.count < remainingSlots else { break }
            bind(slotId: slot.id, to: pcId)
            if network.hub.bindings[slot.id] == pcId {
                newlyBound.append(slot.id)
            }
        }
        return newlyBound
    }

    func forgetApply(on connectionId: String) {
        guard applyTarget?.connectionId == connectionId else { return }
        clearRemovedBindingApply()
    }

    func dismissApply() {
        if applyCancellable(bindingProgress) {
            let connectionId = state.watchConnectionId ?? applyTarget?.connectionId
            let rollback = state.rollback
            state.rollback = nil
            advanceApply(.cancelled)
            if let connectionId, network.hub.summary(connectionId)?.live == .connecting {
                if ConnectionHub.isMoonlight(connectionId) {
                    network.moonlight.disconnect(hostId: connectionId, suppressAutoReconnect: false)
                } else {
                    hooks.onStopReaching?(connectionId)
                    network.wifi.disconnect(id: connectionId, suppressAutoReconnect: false)
                }
            }
            if let rollback {
                rollback.restore(pads: pads, hub: network.hub, pad: bindablePad(rollback.slotId))
                routes.refresh()
            }
            return
        }
        advanceApply(.dismissed)
    }

    func destination(slotId: String) -> DestinationFact? {
        guard let row = network.hub.boundConnection(slotId: slotId) else { return nil }
        let updating = network.wifi.get(row.id)?.isRegisteringController ?? false
        return DestinationFact(id: row.id, name: row.name, health: linkHealth(row.live), updating: updating)
    }

    func standingDestination(slotId: String) -> DestinationFact? {
        guard let row = network.hub.standingBoundConnection(slotId: slotId) else { return nil }
        return DestinationFact(id: row.id, name: row.name, health: linkHealth(row.live), updating: false)
    }

    func followAttachedPads() {
        withObservationTracking {
            _ = pads.slots
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.attachedPadsChanged() }
        }
    }

    func clientChanged() {
        hooks.onClientChangedSync?()
        routes.refresh()
        guard let watchConnId = state.watchConnectionId,
              sessionIsUp(network.hub.summary(watchConnId)?.live) else { return }
        advanceApply(.putSent)
    }

    func slotConfirmed(connectionId: String, slotId: String) {
        let target = ApplyTarget(slotId: slotId, connectionId: connectionId)
        if applyTarget == target, applyEndedFailed(bindingProgress), bindingProgress != .failed(.cancelled) {
            advanceApply(.dismissed)
        }
        guard state.watchSlotId == slotId, state.watchConnectionId == connectionId else { return }
        advanceApply(.hostConfirmed)
    }

    func dismissFailedApply(on connectionId: String) {
        guard applyTarget?.connectionId == connectionId, applyEndedFailed(bindingProgress) else { return }
        advanceApply(.dismissed)
    }

    func slotRefused(_ slotId: String) {
        network.hub.release(slotId: slotId)
        routes.refresh()
        guard state.watchSlotId == slotId else { return }
        advanceApply(.hostRejected)
    }

    func handleLinkFailed(for connectionId: String, failure: ConnectionFailure) {
        guard endsAReach(failure), state.watchConnectionId == connectionId else { return }
        advanceApply(.linkFailed)
    }

    func cancelApplyWatch() {
        endApplyWatch()
    }
}

private extension BindingApplyCoordinator {
    func attachedPadsChanged() {
        let present = presentSlotIds
        network.hub.keepPresent(present)
        if let watchSlot = state.watchSlotId, !present.contains(watchSlot) {
            advanceApply(.padGone)
        }
        routes.refresh()
        hooks.onCheckSetupBluetooth?()
        followAttachedPads()
    }

    func captureRollback(slotId: String, targetConnectionId: String) -> ApplyRollback {
        ApplyRollback.capture(slotId: slotId, targetConnectionId: targetConnectionId, pads: pads, hub: network.hub)
    }

    func bindablePad(_ slotId: String) -> BindablePad? {
        if let slot = pads.slots.first(where: { $0.id == slotId }) {
            guard slot.readable else { return nil }
            return BindablePad(capabilities: slot.capabilities, family: slot.family.emulatedPad)
        }
        guard slotId == onScreenSlotId else { return nil }
        return BindablePad(capabilities: routes.onScreenCapabilities, family: InputKind.onScreen.defaultEmulation)
    }

    func applyPath(_ connectionId: String) -> ApplyPath {
        guard !ConnectionHub.isMoonlight(connectionId) else { return .durable }
        return sessionIsUp(network.hub.summary(connectionId)?.live) ? .hostLive : .waitingForLink
    }

    func follow(_ path: ApplyPath, slotId: String, connectionId: String) {
        switch path {
        case .durable:
            break
        case .hostLive:
            watchApply(slotId: slotId, connectionId: connectionId)
        case .waitingForLink:
            watchApply(slotId: slotId, connectionId: connectionId)
            if network.hub.summary(connectionId)?.live != .connecting {
                hooks.onConnect?(connectionId)
            }
        }
    }

    func watchApply(slotId: String, connectionId: String) {
        state.watchSlotId = slotId
        state.watchConnectionId = connectionId
        applyBudgetTicker.start(every: applyBudgetSeconds) { [weak self] in
            self?.advanceApply(.budgetSpent)
        }
    }

    func endApplyWatch() {
        applyBudgetTicker.stop()
        state.watchSlotId = nil
        state.watchConnectionId = nil
    }

    func clearRemovedBindingApply() {
        if applyInFlight(bindingProgress) {
            advanceApply(.cancelled)
        }
        advanceApply(.dismissed)
        state.rollback = nil
        setApplyTarget(nil)
    }

    func advanceApply(_ event: ApplyEvent) {
        let before = bindingProgress
        let next = reduceApply(before, event)
        if next != before {
            applyRun.updateState { ApplyRun(target: $0.target, progress: next) }
        }
        if applyInFlight(before), !applyInFlight(next) {
            endApplyWatch()
            if event != .cancelled {
                state.rollback = nil
            }
        }
    }
}
