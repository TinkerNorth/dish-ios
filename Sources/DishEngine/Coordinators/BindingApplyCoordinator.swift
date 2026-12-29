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

struct ApplyRollback {
    let slotId: String
    let targetConnectionId: String
    let priorConnectionId: String?
    let priorPickedType: EmulatedPad?
    let priorTargetRememberedEmulation: EmulatedPad?
    let priorMoonlightType: Int?
}

private struct BindablePad {
    let capabilities: ControllerCapabilities
    let family: EmulatedPad
}

/// Layer-3 non-`@Observable` coordinator owning pad-to-PC bindings, atomic apply
/// state machine & rollback, `Ticker`-backed 15 s apply budget, `InputRouting` /
/// `ReturnPathRouter` / `MoonlightFeedbackRouter` publishing, and standing binding recall.
@MainActor
package final class BindingApplyCoordinator {
    struct ApplyWatchState {
        var applyTarget: ApplyTarget?
        var watchSlotId: String?
        var watchConnectionId: String?
        var rollback: ApplyRollback?
        var pendingRollback: ApplyRollback?
        var lastDesired: [String: [MoonlightPadRequest]] = [:]
    }

    let bindingProgressSource = StateSource<ApplyProgress>(initial: .idle)

    private let pads: ControllerStack
    private let network: NetworkStack
    let routing = InputRouting()
    private let returnPaths: ReturnPathRouter
    private let moonlightFeedback: MoonlightFeedbackRouter
    private let applyBudgetTicker: any Ticker
    private var state = ApplyWatchState()
    private var hooks = Hooks()

    struct Hooks {
        var readOnScreenCapabilities: (@MainActor () -> ControllerCapabilities)?
        var readForwardingFlags: (@MainActor (String) -> ForwardingFlags)?
        var readPairedFacts: (@MainActor () -> [ConnectionFact])?
        var onRememberPhysical: (@MainActor (String) -> Void)?
        var onPushTrackpadPicks: (@MainActor () -> Void)?
        var onSyncOnScreenBattery: (@MainActor () -> Void)?
        var onSyncDiscovery: (@MainActor () -> Void)?
        var onConnect: (@MainActor (String) -> Void)?
        var onStopReaching: (@MainActor (String) -> Void)?
        var onClientChangedSync: (@MainActor () -> Void)?
        var onCheckSetupBluetooth: (@MainActor () -> Void)?
    }

    package init(
        pads: ControllerStack,
        network: NetworkStack,
        applyBudgetTicker: any Ticker = TimerTicker()
    ) {
        self.pads = pads
        self.network = network
        self.applyBudgetTicker = applyBudgetTicker
        returnPaths = ReturnPathRouter(feedback: pads.source.feedback)
        moonlightFeedback = MoonlightFeedbackRouter(feedback: pads.source.feedback)
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
    }

    var bindingProgress: ApplyProgress { bindingProgressSource.state }
    var isWatchingApply: Bool { state.watchSlotId != nil }
    var hasApplyRollback: Bool { state.rollback != nil }

    func setTestApplyState(target: ApplyTarget?, progress: ApplyProgress) {
        state.applyTarget = target
        bindingProgressSource.setState(progress)
    }

    var applyFact: ApplyFact? {
        guard let target = state.applyTarget, bindingProgress != .idle else { return nil }
        return ApplyFact(slotId: target.slotId, connectionId: target.connectionId, progress: bindingProgress)
    }

    var presentSlotIds: Set<String> {
        Set(pads.slots.filter(\.readable).map(\.id)).union([onScreenSlotId])
    }

    func clearLastDesired() { state.lastDesired = [:] }
    func wireMoonlightFeedback() { moonlightFeedback.wire(network.moonlight.connections) }

    func bind(slotId: String, to connectionId: String) {
        let rollback = state.pendingRollback ?? captureApplyRollback(slotId: slotId, targetConnectionId: connectionId)
        state.pendingRollback = nil
        state.applyTarget = ApplyTarget(slotId: slotId, connectionId: connectionId)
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
        refreshRouting()
        follow(path, slotId: slotId, connectionId: connectionId)
    }

    func applyBindingDraft(
        slotId: String,
        connectionId: String,
        emulateAs: EmulatedPad,
        hostEmulateType: Int? = nil
    ) {
        guard let pad = bindablePad(slotId) else {
            state.applyTarget = ApplyTarget(slotId: slotId, connectionId: connectionId)
            state.rollback = nil
            advanceApply(.padGone)
            return
        }
        state.pendingRollback = captureApplyRollback(slotId: slotId, targetConnectionId: connectionId)
        if emulateAs == pad.family {
            pads.types.clear(slotId)
        } else {
            pads.types.setType(emulateAs, for: slotId)
        }
        pads.perPcEmulation.remember(emulateAs, slotId: slotId, connectionId: connectionId)
        bind(slotId: slotId, to: connectionId)
        if ConnectionHub.isMoonlight(connectionId), network.hub.bindings[slotId] == connectionId {
            network.hub.setMoonlightEmulatedType(slotId: slotId, hostEmulateType)
            refreshRouting()
        }
    }

    func unbind(slotId: String) {
        if state.applyTarget?.slotId == slotId {
            clearRemovedBindingApply()
        }
        network.hub.unbind(slotId: slotId)
        refreshRouting()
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
        guard state.applyTarget?.connectionId == connectionId else { return }
        clearRemovedBindingApply()
    }

    func dismissApply() {
        if applyCancellable(bindingProgress) {
            let connectionId = state.watchConnectionId ?? state.applyTarget?.connectionId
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
                restoreApplyRollback(rollback)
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

    func refreshRouting() {
        let snapshot = currentRoutingSnapshot()
        routing.publish(snapshot, to: pads.source.processor)
        returnPaths.wire(network.wifi.connections.mapValues { $0 as any FeedbackRouteTarget })
        returnPaths.route(snapshot, global: pads.features.flags)
        moonlightFeedback.route(snapshot, global: pads.features.flags)
        pushSlotFlags()
        hooks.onPushTrackpadPicks?()
        refreshMoonlightDesire()
        hooks.onSyncOnScreenBattery?()
        hooks.onSyncDiscovery?()
    }

    func pushSlotFlags() {
        for conn in network.wifi.connections.values {
            let flags = Dictionary(uniqueKeysWithValues: conn.boundSlotIds.map {
                ($0, hooks.readForwardingFlags?($0) ?? pads.features.flags)
            })
            conn.setSlotFlags(flags)
        }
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
        refreshRouting()
        guard let watchConnId = state.watchConnectionId,
              sessionIsUp(network.hub.summary(watchConnId)?.live) else { return }
        advanceApply(.putSent)
    }

    func slotConfirmed(connectionId: String, slotId: String) {
        let target = ApplyTarget(slotId: slotId, connectionId: connectionId)
        if state.applyTarget == target, applyEndedFailed(bindingProgress), bindingProgress != .failed(.cancelled) {
            advanceApply(.dismissed)
        }
        guard state.watchSlotId == slotId, state.watchConnectionId == connectionId else { return }
        advanceApply(.hostConfirmed)
    }

    func dismissFailedApply(on connectionId: String) {
        guard state.applyTarget?.connectionId == connectionId, applyEndedFailed(bindingProgress) else { return }
        advanceApply(.dismissed)
    }

    func slotRefused(_ slotId: String) {
        network.hub.release(slotId: slotId)
        refreshRouting()
        guard state.watchSlotId == slotId else { return }
        advanceApply(.hostRejected)
    }

    func handleLinkFailed(for connectionId: String, failure: ConnectionFailure) {
        guard endsAReach(failure), state.watchConnectionId == connectionId else { return }
        advanceApply(.linkFailed)
    }
}

private extension BindingApplyCoordinator {
    func attachedPadsChanged() {
        let present = presentSlotIds
        network.hub.keepPresent(present)
        if let watchSlot = state.watchSlotId, !present.contains(watchSlot) {
            advanceApply(.padGone)
        }
        refreshRouting()
        hooks.onCheckSetupBluetooth?()
        followAttachedPads()
    }

    func captureApplyRollback(slotId: String, targetConnectionId: String) -> ApplyRollback {
        ApplyRollback(
            slotId: slotId,
            targetConnectionId: targetConnectionId,
            priorConnectionId: network.hub.bindings[slotId],
            priorPickedType: pads.types.typeFor(slotId),
            priorTargetRememberedEmulation: pads.perPcEmulation.remembered(slotId: slotId, connectionId: targetConnectionId),
            priorMoonlightType: network.hub.hostEmulation(slotId: slotId)?.type
        )
    }

    func restoreApplyRollback(_ rollback: ApplyRollback) {
        if let priorType = rollback.priorPickedType {
            pads.types.setType(priorType, for: rollback.slotId)
        } else {
            pads.types.clear(rollback.slotId)
        }
        if let priorRemembered = rollback.priorTargetRememberedEmulation {
            pads.perPcEmulation.remember(priorRemembered, slotId: rollback.slotId, connectionId: rollback.targetConnectionId)
        } else {
            pads.perPcEmulation.forget(slotId: rollback.slotId, connectionId: rollback.targetConnectionId)
        }
        guard let priorId = rollback.priorConnectionId else {
            network.hub.unbind(slotId: rollback.slotId)
            refreshRouting()
            return
        }
        if priorId != rollback.targetConnectionId {
            network.hub.unbind(slotId: rollback.slotId)
        }
        if let pad = bindablePad(rollback.slotId) {
            let resolved = rollback.priorPickedType ?? pad.family
            let restored = network.hub.bind(
                slotId: rollback.slotId,
                connectionId: priorId,
                capabilities: pad.capabilities,
                emulateAs: resolved,
                pick: rollback.priorPickedType
            )
            if restored, ConnectionHub.isMoonlight(priorId) {
                network.hub.setMoonlightEmulatedType(slotId: rollback.slotId, rollback.priorMoonlightType)
            }
        }
        refreshRouting()
    }

    func bindablePad(_ slotId: String) -> BindablePad? {
        if let slot = pads.slots.first(where: { $0.id == slotId }) {
            guard slot.readable else { return nil }
            return BindablePad(capabilities: slot.capabilities, family: slot.family.emulatedPad)
        }
        guard slotId == onScreenSlotId else { return nil }
        let caps = hooks.readOnScreenCapabilities?()
            ?? ControllerCapabilities(hasMotion: false, hasTouchpad: true, hasRumble: true, hasBattery: true)
        return BindablePad(capabilities: caps, family: InputKind.onScreen.defaultEmulation)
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
        state.applyTarget = nil
    }

    func advanceApply(_ event: ApplyEvent) {
        let before = bindingProgress
        let next = reduceApply(before, event)
        if next != before {
            bindingProgressSource.setState(next)
        }
        if applyInFlight(before), !applyInFlight(next) {
            endApplyWatch()
            if event != .cancelled {
                state.rollback = nil
            }
        }
    }

    func currentRoutingSnapshot() -> RoutingSnapshot {
        var snapshot = RoutingSnapshot()
        for (slotId, connectionId) in network.hub.bindings {
            let flags = hooks.readForwardingFlags?(slotId) ?? pads.features.flags
            if let conn = network.wifi.get(connectionId) {
                addSatelliteRoute(&snapshot, slotId: slotId, conn: conn, flags: flags)
            } else if let host = network.moonlight.connections[connectionId] {
                let number = host.link.pad(for: slotId)?.number ?? 0
                snapshot.bySlot[slotId] = Route(
                    sink: MoonlightPadSink(link: host.link, slotId: slotId),
                    slot: SlotIndex(Int(number)),
                    flags: flags
                )
            }
        }
        return snapshot
    }

    func addSatelliteRoute(_ snapshot: inout RoutingSnapshot, slotId: String, conn: WifiConnection, flags: ForwardingFlags) {
        guard let index = conn.controllerIndex(of: slotId) else { return }
        if let client = conn.client {
            snapshot.bySlot[slotId] = Route(sink: client, slot: SlotIndex(index), flags: flags)
        }
        let pad = SatellitePadKey(connectionId: conn.id, controllerIndex: index)
        snapshot.bySatellitePad[pad] = BoundSlotRoute(slotId: slotId, flags: flags)
    }

    func refreshMoonlightDesire() {
        let moonlight = network.moonlight
        let caps = hooks.readOnScreenCapabilities?()
            ?? ControllerCapabilities(hasMotion: false, hasTouchpad: true, hasRumble: true, hasBattery: true)
        let carriable = pads.slots + [ControllerSlot(id: onScreenSlotId, name: "", capabilities: caps)]
        let types = Dictionary(uniqueKeysWithValues: moonlight.rememberedHosts.map { ($0.id, $0.emulatedType) })
        let desired = MoonlightDesire.desiredPads(
            bindings: network.hub.bindings,
            hostIds: Set(types.keys).union(moonlight.connections.keys),
            slots: carriable,
            bindingTypes: Dictionary(moonlight.rememberedBindings.map { ($0.slotId, $0.controllerType) }) { _, last in last },
            hostTypes: { types[$0] ?? Int(MoonlightControllerType.auto) },
            preferences: pads.switches.state,
            global: pads.features.flags
        )
        guard desired != state.lastDesired else { return }
        state.lastDesired = desired
        moonlight.applyDesired(desired)
    }
}

func applyEndedFailed(_ progress: ApplyProgress) -> Bool {
    if case .failed = progress { return true }
    return false
}

func sessionIsUp(_ live: LinkState?) -> Bool {
    live == .connected || live == .unstable
}

func linkHealth(_ live: LinkState) -> LinkHealth {
    switch live {
    case .connected: .online
    case .connecting: .connecting
    case .unstable, .stale, .saved, .ready: .lost
    }
}
