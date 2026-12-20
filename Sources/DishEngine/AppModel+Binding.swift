// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// The bind in flight: which pad on which satellite, and the budget that
/// ends it when the satellite never answers.
struct ApplyWatch {
    let slotId: String
    let connectionId: String
    let budget: Task<Void, Never>
}

/// How long an apply waits for the satellite before it reads unreachable.
let applyBudgetNs: UInt64 = 15_000_000_000

/// The pad and the PC of the last bind asked for, which the apply fact
/// names until the overlay is dismissed.
struct ApplyTarget: Equatable {
    let slotId: String
    let connectionId: String
}

/// Pre-apply state captured before starting an apply so cancelling mid-flight
/// restores the prior binding or unbinds cleanly if newly created (D-84.1).
struct ApplyRollback {
    let slotId: String
    let targetConnectionId: String
    let priorConnectionId: String?
    let priorPickedType: EmulatedPad?
    let priorTargetRememberedEmulation: EmulatedPad?
    let priorMoonlightType: Int?
}

/// What a bind claims for a slot: the pad's hardware and the pad it is
/// emulated as when the person picked none.
private struct BindablePad {
    let capabilities: ControllerCapabilities
    let family: EmulatedPad
}

/// Initial draft seed for the unified `ControllerPage` binding flow (M-2, D-5, D-82).
package struct BindingDraftSeed: Equatable {
    package let destinationId: String?
    package let emulateAs: EmulatedPad
    package let hostEmulateType: Int?
    package let autoPreselected: Bool

    package init(
        destinationId: String?,
        emulateAs: EmulatedPad,
        hostEmulateType: Int?,
        autoPreselected: Bool
    ) {
        self.destinationId = destinationId
        self.emulateAs = emulateAs
        self.hostEmulateType = hostEmulateType
        self.autoPreselected = autoPreselected
    }
}

/// Binding a pad to a satellite: the binding, the pick and the switches go
/// out with the session PUT (or the per-slot PUT while live), and the apply
/// follows the satellite until it carries the pad, refuses it, or the
/// budget runs out. Each bound pad's feed gets its route from here, set when
/// the satellite's session comes up and cleared when it goes down.
package extension AppModel {

    /// Bind the pad, or the on-screen gamepad while it is listed, to the PC.
    /// A satellite with no session is reached for and the bind rides its
    /// session PUT; a Moonlight host takes the pad when its session next
    /// converges, so the bind is done at once.
    func bind(slotId: String, to connectionId: String) {
        let rollback = pendingApplyRollback ?? captureApplyRollback(slotId: slotId, targetConnectionId: connectionId)
        pendingApplyRollback = nil
        applyTarget = ApplyTarget(slotId: slotId, connectionId: connectionId)
        guard let pad = bindablePad(slotId) else {
            applyRollback = nil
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
            applyRollback = nil
            return advanceApply(.hostRejected)
        }
        applyRollback = applyInFlight(bindingProgress) ? rollback : nil
        pads.perPcEmulation.remember(resolvedEmulation, slotId: slotId, connectionId: connectionId)
        refreshRouting()
        follow(path, slotId: slotId, connectionId: connectionId)
    }

    /// Atomic apply from unified `ControllerPage` (D-70, D-82, M-2): sets the emulated
    /// type (including Moonlight protocol override when applicable), remembers it per-PC
    /// (D-5), and binds the controller to `connectionId`.
    func applyBindingDraft(
        slotId: String,
        connectionId: String,
        emulateAs: EmulatedPad,
        hostEmulateType: Int? = nil
    ) {
        pendingApplyRollback = captureApplyRollback(slotId: slotId, targetConnectionId: connectionId)
        let family = pads.slots.first { $0.id == slotId }?.family.emulatedPad
        if emulateAs == family {
            pads.types.clear(slotId)
        } else {
            pads.types.setType(emulateAs, for: slotId)
        }
        pads.perPcEmulation.remember(emulateAs, slotId: slotId, connectionId: connectionId)
        bind(slotId: slotId, to: connectionId)
        if ConnectionHub.isMoonlight(connectionId) {
            network.hub.setMoonlightEmulatedType(slotId: slotId, hostEmulateType)
            refreshRouting()
        }
    }

    private func captureApplyRollback(slotId: String, targetConnectionId: String) -> ApplyRollback {
        ApplyRollback(
            slotId: slotId,
            targetConnectionId: targetConnectionId,
            priorConnectionId: network.hub.bindings[slotId],
            priorPickedType: pads.types.typeFor(slotId),
            priorTargetRememberedEmulation: pads.perPcEmulation.remembered(slotId: slotId, connectionId: targetConnectionId),
            priorMoonlightType: network.hub.hostEmulation(slotId: slotId)?.type
        )
    }

    /// Remembered per-PC `EmulatedPad` map keyed by connection id for `slotId` (D-5).
    func rememberedEmulations(slotId: String) -> [String: EmulatedPad] {
        pads.perPcEmulation.allRemembered(slotId: slotId)
    }

    /// Initial unified draft values for `ControllerPage` (D-82): keeps the current
    /// binding when bound, or pre-selects a single ready/selectable PC plus its
    /// remembered `EmulatedPad` (D-5) when unbound.
    func unifiedBindingDraftSeed(slotId: String) -> BindingDraftSeed {
        let controller = controllerFacts.first { $0.id == slotId }
        let fallback = controller?.emulateAs ?? InputKind.onScreen.defaultEmulation
        if let currentDestination = controller?.destination?.id {
            let hostType = controller?.hostEmulation.flatMap { $0.isOverride ? $0.type : nil }
            return BindingDraftSeed(
                destinationId: currentDestination,
                emulateAs: fallback,
                hostEmulateType: hostType,
                autoPreselected: false
            )
        }
        let selectable = pairedFacts.filter { pc in
            guard pc.state != .needsPairing else { return false }
            guard pc.kind == .satellite else { return true }
            return pc.boundControllerIds.contains(slotId) || pc.boundControllerIds.count + pc.otherSlots < pc.maxControllers
        }
        let ready = selectable.filter { pc in
            switch pc.state {
            case .online, .unsteady: true
            case .connecting, .offline, .needsPairing: false
            }
        }
        let preselected: ConnectionFact? = if ready.count == 1 {
            ready.first
        } else if ready.isEmpty, selectable.count == 1 {
            selectable.first
        } else {
            nil
        }
        let emulateAs = preselected.flatMap { pads.perPcEmulation.remembered(slotId: slotId, connectionId: $0.id) } ?? fallback
        return BindingDraftSeed(
            destinationId: preselected?.id,
            emulateAs: emulateAs,
            hostEmulateType: nil,
            autoPreselected: preselected != nil
        )
    }

    /// Initial draft values for binding state tests (current destination & emulated pad).
    func bindingDraftSeed(slotId: String) -> (destinationId: String?, emulateAs: EmulatedPad) {
        let controller = controllersFacts.controllers.first { $0.id == slotId }
        return (controller?.destination?.id, controller?.emulateAs ?? InputKind.onScreen.defaultEmulation)
    }

    /// A pad iOS lists, or the on-screen gamepad, which is always one of
    /// the controllers; nothing else can be bound.
    private func bindablePad(_ slotId: String) -> BindablePad? {
        if let slot = pads.slots.first(where: { $0.id == slotId }) {
            return BindablePad(capabilities: slot.capabilities, family: slot.family.emulatedPad)
        }
        guard slotId == onScreenSlotId else { return nil }
        return BindablePad(capabilities: onScreenCapabilities, family: InputKind.onScreen.defaultEmulation)
    }

    /// The bind the apply follows; nil while none is in flight or shown.
    internal var applyFact: ApplyFact? {
        guard let target = applyTarget, bindingProgress != .idle else { return nil }
        return ApplyFact(slotId: target.slotId, connectionId: target.connectionId, progress: bindingProgress)
    }

    /// A Moonlight binding is a durable intent; a satellite's session takes
    /// the PUT at once when up, else its link has to come up first.
    private func applyPath(_ connectionId: String) -> ApplyPath {
        guard !ConnectionHub.isMoonlight(connectionId) else { return .durable }
        return sessionIsUp(network.hub.summary(connectionId)?.live) ? .hostLive : .waitingForLink
    }

    private func follow(_ path: ApplyPath, slotId: String, connectionId: String) {
        switch path {
        case .durable:
            break
        case .hostLive:
            watchApply(slotId: slotId, connectionId: connectionId)
        case .waitingForLink:
            watchApply(slotId: slotId, connectionId: connectionId)
            reachFor(connectionId)
        }
    }

    /// The pad lets go of its PC; its route clears, and a Moonlight host
    /// forgets the binding it remembered for it.
    func unbind(slotId: String) {
        network.hub.unbind(slotId: slotId)
        refreshRouting()
    }

    /// The apply's overlay went away (cancels any in-flight bind or host apply,
    /// rolling back to the prior binding or unbinding cleanly if newly created, or
    /// clears an ended run's overlay state).
    func dismissApply() {
        if applyCancellable(bindingProgress) {
            let connectionId = applyWatch?.connectionId ?? applyTarget?.connectionId
            let rollback = applyRollback
            applyRollback = nil
            advanceApply(.cancelled)
            if let connectionId, network.hub.summary(connectionId)?.live == .connecting {
                disconnect(connectionId)
            }
            if let rollback {
                restoreApplyRollback(rollback)
            }
            return
        }
        advanceApply(.dismissed)
    }

    private func restoreApplyRollback(_ rollback: ApplyRollback) {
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
            unbind(slotId: rollback.slotId)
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

    /// The PC the controller is bound to and how it is answering; nil while
    /// unbound.
    internal func destination(slotId: String) -> DestinationFact? {
        guard let row = network.hub.boundConnection(slotId: slotId) else { return nil }
        let updating = network.wifi.get(row.id)?.isRegisteringController ?? false
        return DestinationFact(id: row.id, name: row.name, health: linkHealth(row.live), updating: updating)
    }

    // MARK: - Routes

    /// One snapshot from the bindings and the live clients: every bound pad
    /// on a live satellite gets that client as its sink under the index it
    /// holds, every pad bound to a Moonlight host its link, the return paths
    /// of both kinds get the same table, each satellite's descriptors take
    /// the pads' switches, and the hosts are asked for what the bindings want.
    internal func refreshRouting() {
        let snapshot = currentRoutingSnapshot()
        routing.publish(snapshot, to: pads.source.processor)
        returnPaths.wire(network.wifi.connections.mapValues { $0 as any FeedbackRouteTarget })
        returnPaths.route(snapshot, global: pads.features.flags)
        moonlightFeedback.route(snapshot, global: pads.features.flags)
        pushSlotFlags()
        pushTrackpadPicks()
        refreshMoonlightDesire()
        syncOnScreenBattery()
        syncContinuousDiscovery()
    }

    private func currentRoutingSnapshot() -> RoutingSnapshot {
        var snapshot = RoutingSnapshot()
        for (slotId, connectionId) in network.hub.bindings {
            let flags = forwardingFlags(slotId: slotId)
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

    /// The satellite's live client under the index the pad holds there, and
    /// the way back to the pad from that index.
    private func addSatelliteRoute(_ snapshot: inout RoutingSnapshot, slotId: String, conn: WifiConnection, flags: ForwardingFlags) {
        guard let index = conn.controllerIndex(of: slotId) else { return }
        if let client = conn.client {
            snapshot.bySlot[slotId] = Route(sink: client, slot: SlotIndex(index), flags: flags)
        }
        let pad = SatellitePadKey(connectionId: conn.id, controllerIndex: index)
        snapshot.bySatellitePad[pad] = BoundSlotRoute(slotId: slotId, flags: flags)
    }

    /// Each satellite's descriptors take the pads' switches.
    internal func pushSlotFlags() {
        for conn in network.wifi.connections.values {
            let flags = Dictionary(uniqueKeysWithValues: conn.boundSlotIds.map { ($0, forwardingFlags(slotId: $0)) })
            conn.setSlotFlags(flags)
        }
    }

    /// The pads iOS lists move: a binding whose pad left lets go, and an
    /// apply waiting on it ends.
    internal func followAttachedPads() {
        withObservationTracking {
            _ = pads.slots
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.attachedPadsChanged() }
        }
    }

    private func attachedPadsChanged() {
        let present = presentSlotIds
        network.hub.keepPresent(present)
        if let watch = applyWatch, !present.contains(watch.slotId) {
            advanceApply(.padGone)
        }
        refreshRouting()
        checkSetupBluetoothControllerAttached()
        followAttachedPads()
    }

    /// The slots a binding may hold: the pads iOS lists, and the on-screen
    /// gamepad, which is always one of the controllers.
    internal var presentSlotIds: Set<String> {
        Set(pads.slots.map(\.id)).union([onScreenSlotId])
    }

    // MARK: - Following the satellite

    internal func clientChanged() {
        clearNoticesOfLiveRows()
        resolvePendingCustomSatellite()
        resolvePendingSetupCustomSatellite()
        refreshRouting()
        syncPlaySessionPointer()
        evaluatePlayLinkGuard()
        guard let watch = applyWatch, sessionIsUp(network.hub.summary(watch.connectionId)?.live) else { return }
        advanceApply(.putSent)
    }

    /// The host carries the pad: the run that waited on it is done, and a
    /// run that had failed on it is moot, so its word goes.
    internal func slotConfirmed(connectionId: String, slotId: String) {
        let target = ApplyTarget(slotId: slotId, connectionId: connectionId)
        if applyTarget == target, applyEndedFailed(bindingProgress), bindingProgress != .failed(.cancelled) {
            advanceApply(.dismissed)
        }
        guard let watch = applyWatch, watch.slotId == slotId, watch.connectionId == connectionId else { return }
        advanceApply(.hostConfirmed)
    }

    /// The person reached for the PC again: a run that had failed on it is
    /// moot, so its word goes and the rows read the link instead.
    internal func dismissFailedApply(on connectionId: String) {
        guard applyTarget?.connectionId == connectionId, applyEndedFailed(bindingProgress) else { return }
        advanceApply(.dismissed)
    }

    internal func slotRefused(_ slotId: String) {
        network.hub.release(slotId: slotId)
        refreshRouting()
        guard applyWatch?.slotId == slotId else { return }
        advanceApply(.hostRejected)
    }

    private func watchApply(slotId: String, connectionId: String) {
        let budget = Task { [weak self] in
            try? await Task.sleep(nanoseconds: applyBudgetNs)
            guard !Task.isCancelled else { return }
            self?.advanceApply(.budgetSpent)
        }
        applyWatch = ApplyWatch(slotId: slotId, connectionId: connectionId, budget: budget)
    }

    private func endApplyWatch() {
        applyWatch?.budget.cancel()
        applyWatch = nil
    }

    private func reachFor(_ connectionId: String) {
        guard network.hub.summary(connectionId)?.live != .connecting else { return }
        connect(connectionId)
    }

    internal func advanceApply(_ event: ApplyEvent) {
        let before = bindingProgress
        let next = reduceApply(before, event)
        if next != before {
            bindingProgress = next
        }
        if applyInFlight(before), !applyInFlight(next) {
            endApplyWatch()
            if event != .cancelled {
                applyRollback = nil
            }
        }
    }
}

/// Whether a run ended in failure, the one word a later success or reach
/// makes moot.
func applyEndedFailed(_ progress: ApplyProgress) -> Bool {
    switch progress {
    case .failed: true
    case .idle, .running, .done: false
    }
}

/// A session is up while it is live or faltering.
func sessionIsUp(_ live: LinkState?) -> Bool {
    switch live {
    case .connected, .unstable: true
    case .stale, .saved, .ready, .connecting, nil: false
    }
}

/// How the PC a controller is bound to is answering: a PC whose acks falter
/// has stopped responding, so its rows read lost while the accessory offers
/// Reconnect (D4); a PC being reached for says so.
func linkHealth(_ live: LinkState) -> LinkHealth {
    switch live {
    case .connected: .online
    case .connecting: .connecting
    case .unstable, .stale, .saved, .ready: .lost
    }
}
