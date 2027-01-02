// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Layer-3 non-`@Observable` coordinator owning remembered per-PC emulations,
/// unified `EditBindingPage` draft seeding, and automatic standing-binding recall.
@MainActor
package final class BindingMemoryCoordinator {
    private let pads: ControllerStack
    private let network: NetworkStack
    private let binding: BindingApplyCoordinator

    var readControllerFacts: (@MainActor () -> [ControllerFact])?
    var readPairedFacts: (@MainActor () -> [ConnectionFact])?

    package init(pads: ControllerStack, network: NetworkStack, binding: BindingApplyCoordinator) {
        self.pads = pads
        self.network = network
        self.binding = binding
    }

    func rememberedEmulations(slotId: String) -> [String: EmulatedPad] {
        pads.perPcEmulation.allRemembered(slotId: slotId)
    }

    func unifiedBindingDraftSeed(slotId: String, preselectedPcId: String?) -> BindingDraftSeed {
        draftFacts(slotId: slotId).opening(preselecting: preselectedPcId)
    }

    func bindingDraft(slotId: String, picking connectionId: String, keeping emulateAs: EmulatedPad) -> BindingDraftSeed {
        draftFacts(slotId: slotId).draft(on: connectionId, keeping: emulateAs)
    }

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

    func restoreStandingBindings() {
        let due = network.hub.takeDueStandingBindings(
            present: binding.presentSlotIds,
            satellites: Set(network.wifi.connections.keys).union(network.wifi.rememberedServers.map(\.id)),
            hosts: Set(network.moonlight.rememberedHosts.map(\.id))
        )
        for standing in due {
            binding.bind(slotId: standing.slotId, to: standing.connectionId)
        }
    }

    private func standingBindingsMoved() {
        restoreStandingBindings()
        observeBindingMemory()
    }

    private func draftFacts(slotId: String) -> BindingDraftFacts {
        BindingDraftFacts(
            slotId: slotId,
            controller: (readControllerFacts?() ?? []).first { $0.id == slotId },
            paired: readPairedFacts?() ?? [],
            remembered: rememberedEmulations(slotId: slotId)
        )
    }
}
