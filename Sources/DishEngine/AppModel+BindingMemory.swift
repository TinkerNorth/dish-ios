// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Initial draft seed for `EditBindingPage` (M-2, D-5, D-82, D-88).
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

package extension AppModel {
    /// Remembered per-PC `EmulatedPad` map keyed by connection id for `slotId` (D-5).
    func rememberedEmulations(slotId: String) -> [String: EmulatedPad] {
        pads.perPcEmulation.allRemembered(slotId: slotId)
    }

    /// Initial draft values for `EditBindingPage` (D-82, D-88): honors an explicit
    /// `preselectedPcId`, keeps the current binding when bound, or pre-selects a
    /// single ready/selectable PC plus its remembered `EmulatedPad` (D-5) when unbound.
    func unifiedBindingDraftSeed(slotId: String, preselectedPcId: String? = nil) -> BindingDraftSeed {
        let controller = controllerFacts.first { $0.id == slotId }
        let fallback = controller?.emulateAs ?? InputKind.onScreen.defaultEmulation
        let selectable = selectableBindingPCs(slotId: slotId)
        if let preselectedPcId, let target = selectable.first(where: { $0.id == preselectedPcId }) {
            let emulateAs = pads.perPcEmulation.remembered(slotId: slotId, connectionId: target.id) ?? fallback
            let isCurrent = controller?.destination?.id == target.id
            let hostType = isCurrent ? controller?.hostEmulation.flatMap { $0.isOverride ? $0.type : nil } : nil
            return BindingDraftSeed(
                destinationId: target.id,
                emulateAs: emulateAs,
                hostEmulateType: hostType,
                autoPreselected: !isCurrent
            )
        }
        if let currentDestination = controller?.destination?.id {
            let hostType = controller?.hostEmulation.flatMap { $0.isOverride ? $0.type : nil }
            return BindingDraftSeed(
                destinationId: currentDestination,
                emulateAs: fallback,
                hostEmulateType: hostType,
                autoPreselected: false
            )
        }
        let preselected = preferredDefaultPC(from: selectable)
        let emulateAs = preselected.flatMap { pads.perPcEmulation.remembered(slotId: slotId, connectionId: $0.id) } ?? fallback
        return BindingDraftSeed(
            destinationId: preselected?.id,
            emulateAs: emulateAs,
            hostEmulateType: nil,
            autoPreselected: preselected != nil
        )
    }

    private func selectableBindingPCs(slotId: String) -> [ConnectionFact] {
        pairedFacts.filter { pc in
            guard pc.state != .needsPairing else { return false }
            guard pc.kind == .satellite else { return true }
            return pc.boundControllerIds.contains(slotId) || pc.boundControllerIds.count + pc.otherSlots < pc.maxControllers
        }
    }

    private func preferredDefaultPC(from selectable: [ConnectionFact]) -> ConnectionFact? {
        let ready = selectable.filter { pc in
            switch pc.state {
            case .online, .unsteady: true
            case .connecting, .offline, .needsPairing: false
            }
        }
        if ready.count == 1 {
            return ready.first
        }
        if ready.isEmpty, selectable.count == 1 {
            return selectable.first
        }
        return nil
    }

    /// Initial draft values for binding state tests (current destination & emulated pad).
    func bindingDraftSeed(slotId: String) -> (destinationId: String?, emulateAs: EmulatedPad) {
        let controller = controllersFacts.controllers.first { $0.id == slotId }
        return (controller?.destination?.id, controller?.emulateAs ?? InputKind.onScreen.defaultEmulation)
    }
}

/// Bindings survive a restart, as the desktops' standing bindings and
/// Android's Moonlight ones do: a remembered binding is bound again without
/// the user once its pad is attached (the on-screen gamepad is always
/// present) and its destination is known here (a satellite pooled or
/// remembered, a Moonlight host on record), whichever comes last.
extension AppModel {

    /// Watches the pads, the pool, and the satellites and hosts on record;
    /// the change is settled by the time the task runs, so what it reads is
    /// the new state.
    func observeBindingMemory() {
        withObservationTracking {
            _ = pads.slots
            _ = network.wifi.connections
            _ = network.wifi.rememberedServers
            _ = network.moonlight.rememberedHosts
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.standingBindingsMoved() }
        }
    }

    private func standingBindingsMoved() {
        restoreStandingBindings()
        observeBindingMemory()
    }

    func restoreStandingBindings() {
        let due = network.hub.takeDueStandingBindings(
            present: presentSlotIds,
            satellites: Set(network.wifi.connections.keys).union(network.wifi.rememberedServers.map(\.id)),
            hosts: Set(network.moonlight.rememberedHosts.map(\.id))
        )
        for standing in due {
            bind(slotId: standing.slotId, to: standing.connectionId)
        }
    }
}
