// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Engine tests for D-88 additions: remembered offline controllers + Forget controller,
/// explicit `preselectedPcId` binding draft seeding, Edit address preserving TLS pins,
/// and `PcDetailPage` live telemetry ticking.
@MainActor
final class AppModelD88Tests: XCTestCase {

    private let dualSense = ControllerSlot(
        id: "pad-ds",
        name: "DualSense Wireless Controller",
        link: .bluetooth,
        capabilities: ControllerCapabilities(hasMotion: true, hasTouchpad: true, hasRumble: true, hasLightbar: true, hasBattery: true),
        battery: BatteryReading(level: 80, state: .discharging),
        family: .dualSense
    )

    private func makeModel(pads: [ControllerSlot] = []) throws -> (AppModel, FakeControllerSource, UserDefaults, ManualTicker) {
        let defaults = try TestDefaults.fresh(self)
        let source = FakeControllerSource(slots: pads)
        let diagTicker = ManualTicker()
        let model = AppModel(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: RecordedLocalNetworkAccess(),
            pads: ControllerStack(source: source, defaults: defaults),
            network: TestNetwork.stack(defaults: defaults),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            diagnostics: DiagnosticsSource(ticker: diagTicker),
            controllerDb: .offline(defaults: defaults)
        )
        return (model, source, defaults, diagTicker)
    }

    func testRememberedControllerPersistsOfflineWithStandingBindingAndForgetsCleanly() throws {
        let (model, source, _, _) = try makeModel(pads: [dualSense])
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        model.network.wifi.store.remember(den)
        model.network.wifi.refreshRemembered()

        model.setControllerName("My Pad", for: "pad-ds")
        model.bind(slotId: "pad-ds", to: den.id)

        source.slots = []
        let offline = try XCTUnwrap(model.controllersFacts.controllers.first { $0.id == "pad-ds" })
        XCTAssertFalse(offline.connected)
        XCTAssertEqual(offline.name, "My Pad")
        XCTAssertNil(offline.batteryPercent)
        XCTAssertEqual(offline.destination?.id, den.id)

        model.forgetController(slotId: "pad-ds")
        XCTAssertNil(model.controllersFacts.controllers.first { $0.id == "pad-ds" })
        XCTAssertNil(model.network.hub.standingConnectionId(slotId: "pad-ds"))
        XCTAssertNil(model.pads.names.name(for: "pad-ds"))
    }

    func testPreselectedPcIdOverridesDefaultSeedAndRestoresD5Emulation() throws {
        let (model, _, _, _) = try makeModel(pads: [dualSense])
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        let office = DiscoveredServer(name: "Office PC", ip: "192.168.1.30", machineId: "office-1")
        model.network.wifi.store.remember(den)
        model.network.wifi.store.remember(office)
        model.network.wifi.refreshRemembered()
        model.pads.perPcEmulation.remember(.switchPro, slotId: "pad-ds", connectionId: office.id)

        let seed = model.unifiedBindingDraftSeed(slotId: "pad-ds", preselectedPcId: office.id)
        XCTAssertEqual(seed.destinationId, office.id)
        XCTAssertEqual(seed.emulateAs, .switchPro)
        XCTAssertTrue(seed.autoPreselected)
    }

    func testUpdateConnectionAddressMigratesSatelliteTLSPinAndPreservesKey() throws {
        let (model, _, _, _) = try makeModel()
        let store = model.network.wifi.store
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", udpPort: 9876, httpPort: 9443, machineId: "den-1")
        store.remember(den)
        store.setSharedKey(String(repeating: "ab", count: 32), for: den.id)
        store.setCertPin(host: "192.168.1.24", fingerprintHex: "deadbeef")
        model.network.wifi.refreshRemembered()

        let portOnly = model.updateConnectionAddress(id: den.id, address: "192.168.1.24:9555", udpPort: "9900")
        XCTAssertEqual(portOnly, den.id)
        XCTAssertEqual(store.certPin(host: "192.168.1.24"), "deadbeef", "port-only edit leaves TLS pin untouched")
        XCTAssertEqual(model.connectionAddressInfo(id: den.id)?.address, "192.168.1.24:9555")
        XCTAssertEqual(model.connectionAddressInfo(id: den.id)?.udpPort, "9900")

        let moved = model.updateConnectionAddress(id: den.id, address: "192.168.1.99:9443", udpPort: "")
        XCTAssertEqual(moved, den.id)
        XCTAssertEqual(store.certPin(host: "192.168.1.99"), "deadbeef", "IP move migrates TLS pin cleanly")
        XCTAssertNil(store.certPin(host: "192.168.1.24"))
        XCTAssertEqual(store.sharedKey(for: den.id), String(repeating: "ab", count: 32))
        XCTAssertEqual(model.connectionAddressInfo(id: den.id)?.address, "192.168.1.99")
    }

    func testPcDetailPageTicksDiagnosticsWhileVisible() throws {
        let (model, _, _, diagTicker) = try makeModel(pads: [dualSense])
        XCTAssertFalse(diagTicker.running)
        model.pageAppeared(.pcDetail)
        XCTAssertTrue(diagTicker.running)
        model.pageDisappeared(.pcDetail)
        XCTAssertFalse(diagTicker.running)
    }
}
