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

    func unifiedBindingDraftSeed(slotId: String, preselectedPcId: String? = nil) -> BindingDraftSeed {
        let controller = (readControllerFacts?() ?? []).first { $0.id == slotId }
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

    func bindingDraftSeed(slotId: String) -> (destinationId: String?, emulateAs: EmulatedPad) {
        let controller = (readControllerFacts?() ?? []).first { $0.id == slotId }
        return (controller?.destination?.id, controller?.emulateAs ?? InputKind.onScreen.defaultEmulation)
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

    private func selectableBindingPCs(slotId: String) -> [ConnectionFact] {
        (readPairedFacts?() ?? []).filter { pc in
            guard pc.state != .needsPairing else { return false }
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
}
