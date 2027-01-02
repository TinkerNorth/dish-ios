// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// End-to-end verification of `X-18`:
/// 1. Forgetting a Satellite or Moonlight PC removes EVERY per-PC artifact
///    (stream settings, per-game settings, per-PC emulated pad picks, remembered
///    per-app control modes, explicit session input mode, wake state, screen
///    grants, bindings, keys, pins).
/// 2. Editing a PC's address when its ID changes migrates EVERY per-PC artifact
///    AND preserves standing bindings and per-PC emulation for currently
///    unplugged controllers.
@MainActor
final class ForgetAndMigrationCompletenessTests: XCTestCase {

    func testForgettingSatelliteRemovesEveryPerPcStoreEntry() throws {
        let defaults = try TestDefaults.fresh(self)
        let container = makeCoordinatorTestContainer(defaults: defaults)
        let pc = DiscoveredServer(name: "Den", ip: "192.168.1.50", machineId: "den-1", macAddress: "AA:BB:CC:DD:EE:FF")
        container.network.wifi.store.remember(pc)
        container.network.wifi.refreshRemembered()
        container.network.wifi.screenGrants.recordGrant(true, for: pc.id)
        container.network.hub.memory.remember(RememberedSatelliteBinding(slotId: "unplugged-pad", satelliteId: pc.id))
        container.pads.perPcEmulation.remember(.xboxWireless, slotId: "unplugged-pad", connectionId: pc.id)
        container.coordinators.controlModes.remember(.hybrid, for: ActivePictureFacts(pcId: pc.id, appId: "hades"))
        container.coordinators.streamSettings.layers.update(for: pc.id) { $0.frameRate = .fps120 }
        container.coordinators.streamSettings.layers.updateGame(for: pc.id, appId: "hades") { $0.codec = .hevc }
        container.coordinators.desktopInput.setSessionInputMode(.desktop, for: pc.id)
        container.connectionsStore.wakePc(pc.id)

        container.connectionsStore.forget(pc.id)

        XCTAssertNil(container.network.wifi.rememberedServer(id: pc.id))
        XCTAssertNil(container.network.wifi.screenGrants.grants[pc.id])
        XCTAssertEqual(
            container.network.hub.memory.bindings(),
            [],
            "unplugged pad standing binding must be removed on forget"
        )
        XCTAssertNil(container.pads.perPcEmulation.remembered(slotId: "unplugged-pad", connectionId: pc.id))
        XCTAssertNil(PadArrangeStore(defaults: defaults).rememberedControlMode(forAppKey: "\(pc.id)::hades"))
        XCTAssertEqual(container.coordinators.streamSettings.layers.sparse(for: pc.id), .empty)
        XCTAssertTrue(container.coordinators.streamSettings.layers.customAppIds(for: pc.id).isEmpty)
        XCTAssertEqual(container.coordinators.wol.wakePhase(for: pc.id), .idle)
    }

    func testForgettingMoonlightRemovesEveryPerPcStoreEntry() async throws {
        let defaults = try TestDefaults.fresh(self)
        let container = makeCoordinatorTestContainer(defaults: defaults)
        var host = MoonlightHost(name: "Living Room", address: "10.0.0.5", uniqueId: "ml-1")
        host.macAddress = "AA:BB:CC:DD:EE:FF"
        container.network.moonlight.rememberPaired(host, paired: true, answeredUniqueId: "ml-1")
        container.network.moonlight.rememberBinding(slotId: "unplugged-pad", hostId: host.id, controllerType: 1)
        container.pads.perPcEmulation.remember(.dualSense, slotId: "unplugged-pad", connectionId: host.id)
        container.coordinators.controlModes.remember(.trackpad, for: ActivePictureFacts(pcId: host.id, appId: "42"))
        container.coordinators.streamSettings.layers.update(for: host.id) { $0.bitrate = .mbps80 }
        container.coordinators.streamSettings.layers.updateGame(for: host.id, appId: "42") { $0.hdr = .on }
        container.coordinators.desktopInput.setSessionInputMode(.desktop, for: host.id)
        container.connectionsStore.wakePc(host.id)

        container.connectionsStore.forget(host.id)
        await container.network.moonlight.awaitQuiet()

        XCTAssertNil(container.network.moonlight.rememberedHost(id: host.id))
        XCTAssertTrue(container.network.moonlight.rememberedBindings.isEmpty)
        XCTAssertNil(container.pads.perPcEmulation.remembered(slotId: "unplugged-pad", connectionId: host.id))
        XCTAssertNil(PadArrangeStore(defaults: defaults).rememberedControlMode(forAppKey: "\(host.id)::42"))
        XCTAssertEqual(container.coordinators.streamSettings.layers.sparse(for: host.id), .empty)
        XCTAssertTrue(container.coordinators.streamSettings.layers.customAppIds(for: host.id).isEmpty)
        XCTAssertEqual(container.coordinators.wol.wakePhase(for: host.id), .idle)
    }

    func testIdMigrationPreservesUnpluggedPadSettingsAndAllPerPcStores() throws {
        let defaults = try TestDefaults.fresh(self)
        let container = makeCoordinatorTestContainer(defaults: defaults, source: FakeControllerSource(slots: []))
        let legacy = DiscoveredServer(name: "Den", ip: "192.168.1.50", udpPort: 9876, pairPort: 9443, httpPort: 9443, machineId: "")
        let oldId = legacy.id
        container.network.wifi.store.remember(legacy)
        container.network.wifi.refreshRemembered()
        container.network.hub.memory.remember(RememberedSatelliteBinding(slotId: "unplugged-pad", satelliteId: oldId))
        container.pads.perPcEmulation.remember(.switchPro, slotId: "unplugged-pad", connectionId: oldId)
        container.coordinators.controlModes.remember(.gamepad, for: ActivePictureFacts(pcId: oldId, appId: "elden"))
        container.coordinators.streamSettings.layers.update(for: oldId) { $0.frameRate = .fps120 }
        container.coordinators.streamSettings.layers.updateGame(for: oldId, appId: "elden") { $0.codec = .hevc }

        let newId = try XCTUnwrap(container.connectionsStore.updateConnectionAddress(id: oldId, address: "192.168.1.99"))
        XCTAssertNotEqual(newId, oldId)

        XCTAssertEqual(
            container.network.hub.standingConnectionId(slotId: "unplugged-pad"),
            newId,
            "ID migration must preserve standing binding for unplugged controllers"
        )
        XCTAssertEqual(
            container.pads.perPcEmulation.remembered(slotId: "unplugged-pad", connectionId: newId),
            .switchPro,
            "ID migration must preserve per-PC emulation for unplugged controllers"
        )
        let reloadedArrange = PadArrangeStore(defaults: defaults)
        XCTAssertEqual(reloadedArrange.rememberedControlMode(forAppKey: "\(newId)::elden"), .gamepad)
        XCTAssertEqual(container.coordinators.streamSettings.layers.sparse(for: newId).frameRate, .fps120)
        XCTAssertEqual(container.coordinators.streamSettings.layers.gameSparse(for: newId, appId: "elden").codec, .hevc)
        XCTAssertNil(reloadedArrange.rememberedControlMode(forAppKey: "\(oldId)::elden"))
        XCTAssertEqual(container.coordinators.streamSettings.layers.sparse(for: oldId), .empty)
    }
}
