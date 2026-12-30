// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// A controller that is remembered while it is away.
@MainActor
final class ControllerInventoryCoordinatorRememberedTests: XCTestCase {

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

    func testRememberedControllerPersistsOfflineWithStandingBindingAndForgetsCleanly() throws {
        let (container, source, _, _) = try makeContainer(pads: [dualSense])
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        container.network.wifi.store.remember(den)
        container.network.wifi.refreshRemembered()

        container.controllersStore.setControllerName("My Pad", for: "pad-ds")
        container.controllersStore.bind(slotId: "pad-ds", to: den.id)

        source.slots = []
        let offline = try XCTUnwrap(container.controllersStore.controllersFacts.controllers.first { $0.id == "pad-ds" })
        XCTAssertFalse(offline.connected)
        XCTAssertEqual(offline.name, "My Pad")
        XCTAssertNil(offline.batteryPercent)
        XCTAssertEqual(offline.destination?.id, den.id)

        container.controllersStore.forgetController(slotId: "pad-ds")
        XCTAssertNil(container.controllersStore.controllersFacts.controllers.first { $0.id == "pad-ds" })
        XCTAssertNil(container.network.hub.standingConnectionId(slotId: "pad-ds"))
        XCTAssertNil(container.pads.names.name(for: "pad-ds"))
    }
}
