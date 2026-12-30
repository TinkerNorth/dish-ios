// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// An apply's word when its pad is unbound, gone or its PC forgotten,
/// through the stores.
@MainActor
final class BindingApplyCoordinatorUnbindTests: XCTestCase {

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

    func testOfflineApplyBindingDraftDoesNotMutatePreferencesAndIdleSatelliteLeavesStreamingFalse() throws {
        let (container, source, _, _) = try makeContainer(pads: [dualSense])
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        container.network.wifi.store.remember(den)
        container.network.wifi.refreshRemembered()
        container.controllersStore.setControllerName("My Pad", for: "pad-ds")
        container.pads.types.setType(.dualSense, for: "pad-ds")
        container.pads.perPcEmulation.remember(.dualSense, slotId: "pad-ds", connectionId: den.id)

        source.slots = []
        container.controllersStore.applyBindingDraft(slotId: "pad-ds", connectionId: den.id, emulateAs: .xboxWireless)
        XCTAssertEqual(container.controllersStore.controllersFacts.apply?.progress, .failed(.padGone))
        XCTAssertEqual(container.pads.types.typeFor("pad-ds"), .dualSense, "offline apply must not mutate picked type")
        XCTAssertEqual(
            container.pads.perPcEmulation.remembered(slotId: "pad-ds", connectionId: den.id),
            .dualSense,
            "offline apply must not mutate per-PC emulation memory"
        )

        XCTAssertFalse(container.hasActiveStreamingSession, "idle remembered PC has no active streaming session")
    }

    func testUnbindingAfterSetupClearsItsCompletedApply() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let host = MoonlightHost(name: "Den", address: "192.0.2.1")
        container.network.moonlight.rememberPaired(host, paired: true)
        container.controllersStore.bind(slotId: dualSense.id, to: host.id)
        XCTAssertEqual(container.controllersStore.controllersFacts.apply?.progress, .done)
        container.controllersStore.unbind(slotId: onScreenSlotId)
        XCTAssertEqual(container.controllersStore.controllersFacts.apply?.progress, .done)

        container.controllersStore.unbind(slotId: dualSense.id)
        XCTAssertNil(container.controllersStore.controllersFacts.apply)
        XCTAssertNil(container.network.hub.standingConnectionId(slotId: dualSense.id))
    }

    func testUnbindingDuringAnApplyEndsItsWatch() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let pc = DiscoveredServer(name: "Den", ip: "192.0.2.1", machineId: "den")
        container.network.wifi.pooledConnection(for: pc).markConnecting()
        container.controllersStore.bind(slotId: dualSense.id, to: pc.id)
        XCTAssertTrue(container.isWatchingApply)

        container.controllersStore.unbind(slotId: dualSense.id)
        container.slotConfirmed(connectionId: pc.id, slotId: dualSense.id)
        XCTAssertFalse(container.isWatchingApply)
        XCTAssertFalse(container.hasApplyRollback)
        XCTAssertNil(container.controllersStore.controllersFacts.apply)
    }

    func testForgettingASatelliteClearsItsFailedApply() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let pc = DiscoveredServer(name: "Den", ip: "192.0.2.1", machineId: "den")
        container.network.wifi.pooledConnection(for: pc).markConnecting()
        container.controllersStore.bind(slotId: dualSense.id, to: pc.id)
        container.slotRefused(dualSense.id)
        XCTAssertEqual(container.controllersStore.controllersFacts.apply?.progress, .failed(.rejected))

        container.connectionsStore.forget(pc.id)
        XCTAssertNil(container.controllersStore.controllersFacts.apply)
    }

    func testForgettingAMoonlightHostClearsOnlyItsApply() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let host = MoonlightHost(name: "Den", address: "192.0.2.1")
        container.network.moonlight.rememberPaired(host, paired: true)
        container.controllersStore.bind(slotId: dualSense.id, to: host.id)
        container.connectionsStore.forget("other")
        XCTAssertEqual(container.controllersStore.controllersFacts.apply?.progress, .done)

        container.forgetMoonlightHost(host.id)
        XCTAssertNil(container.controllersStore.controllersFacts.apply)
    }
}
