// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// The draft a binding page opens with.
@MainActor
final class BindingMemoryCoordinatorSeedTests: XCTestCase {

    private let dualSense = ControllerSlot(
        id: "pad-ds",
        name: "DualSense Wireless Controller",
        link: .bluetooth,
        capabilities: ControllerCapabilities(hasMotion: true, hasTouchpad: true, hasRumble: true, hasLightbar: true, hasBattery: true),
        battery: BatteryReading(level: 80, state: .discharging),
        family: .dualSense
    )

    private func makeContainer(pads: [ControllerSlot] = []) throws -> (AppContainer, FakeControllerSource, UserDefaults, ManualTicker) {
        let defaults = try TestDefaults.fresh(self)
        let source = FakeControllerSource(slots: pads)
        let diagTicker = ManualTicker()
        let container = makeCoordinatorTestContainer(defaults: defaults, diagnosticsTicker: diagTicker, source: source)
        return (container, source, defaults, diagTicker)
    }

    func testPreselectedPcIdOverridesDefaultSeedAndRestoresD5Emulation() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        let office = DiscoveredServer(name: "Office PC", ip: "192.168.1.30", machineId: "office-1")
        container.network.wifi.store.remember(den)
        container.network.wifi.store.remember(office)
        container.network.wifi.refreshRemembered()
        container.pads.perPcEmulation.remember(.switchPro, slotId: "pad-ds", connectionId: office.id)

        let seed = container.controllersStore.unifiedBindingDraftSeed(slotId: "pad-ds", preselectedPcId: office.id)
        XCTAssertEqual(seed.destinationId, office.id)
        XCTAssertEqual(seed.emulateAs, .switchPro)
        XCTAssertTrue(seed.autoPreselected)
    }
}
