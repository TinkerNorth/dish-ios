// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

@MainActor
final class BindingApplyCoordinatorCancelTests: XCTestCase {

    private var fixture: SatelliteModelFixture!

    override func setUp() async throws {
        fixture = try SatelliteModelFixture(self)
    }

    override func tearDown() async throws {
        fixture?.tearDown()
        fixture = nil
    }

    private var container: AppContainer {
        fixture.container
    }

    func testDismissApplyDuringApplyingOnHostCancelsAndUnbindsNewBinding() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        container.controllersStore.applyBindingDraft(slotId: "pad", connectionId: fixture.serverId, emulateAs: .xboxWireless)
        XCTAssertEqual(container.bindingProgress, .running(.applyingOnHost))
        XCTAssertTrue(container.isWatchingApply)

        container.controllersStore.dismissApply()
        XCTAssertEqual(container.bindingProgress, .failed(.cancelled))
        XCTAssertFalse(container.isWatchingApply)
        XCTAssertEqual(container.network.hub.bindings, [:])
        XCTAssertNil(container.routing.table.get("pad"))
        XCTAssertNil(container.shellFacts.controllers.first?.destination)
        XCTAssertNil(container.pads.types.typeFor("pad"))
        XCTAssertNil(container.pads.perPcEmulation.remembered(slotId: "pad", connectionId: fixture.serverId))

        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(container.bindingProgress, .failed(.cancelled), "late PUT response never overwrites cancellation")
        XCTAssertEqual(container.network.hub.bindings, [:])
    }

    func testDismissApplyDuringApplyingOnHostRestoresPriorBinding() async {
        let hostId = "moonlight:10.0.0.5"
        let host = MoonlightHost(name: "Study PC", address: "10.0.0.5", uniqueId: "abc")
        fixture.network.moonlight.store.put(RememberedMoonlightHost(host: host, paired: true))
        fixture.network.moonlight.publishRemembered()

        container.controllersStore.applyBindingDraft(
            slotId: "pad",
            connectionId: hostId,
            emulateAs: .dualShock4,
            hostEmulateType: Int(MoonlightControllerType.nintendo)
        )
        XCTAssertEqual(container.network.hub.bindings, ["pad": hostId])
        XCTAssertEqual(container.bindingProgress, .done)
        container.controllersStore.dismissApply()

        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        container.controllersStore.applyBindingDraft(slotId: "pad", connectionId: fixture.serverId, emulateAs: .xboxWireless)
        XCTAssertEqual(container.bindingProgress, .running(.applyingOnHost))

        container.controllersStore.dismissApply()
        XCTAssertEqual(container.bindingProgress, .failed(.cancelled))
        XCTAssertFalse(container.isWatchingApply)
        XCTAssertEqual(container.network.hub.bindings, ["pad": hostId], "cancelling restores the prior destination binding")
        XCTAssertEqual(container.pads.types.typeFor("pad"), .dualShock4)
        XCTAssertEqual(container.network.hub.hostEmulation(slotId: "pad")?.type, Int(MoonlightControllerType.nintendo))
        XCTAssertNil(container.pads.perPcEmulation.remembered(slotId: "pad", connectionId: fixture.serverId))

        fixture.network.moonlight.applyDesired([:])
        await fixture.network.moonlight.awaitQuiet()
    }

    func testDismissApplyDuringSameHostEmulateEditRestoresPriorEmulation() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        container.controllersStore.applyBindingDraft(slotId: "pad", connectionId: fixture.serverId, emulateAs: .dualSense)
        let applied = await fixture.waitUntil { self.container.bindingProgress == .done }
        XCTAssertTrue(applied)
        container.controllersStore.dismissApply()

        container.controllersStore.applyBindingDraft(slotId: "pad", connectionId: fixture.serverId, emulateAs: .xboxWireless)
        XCTAssertEqual(container.bindingProgress, .running(.applyingOnHost))

        container.controllersStore.dismissApply()
        XCTAssertEqual(container.bindingProgress, .failed(.cancelled))
        XCTAssertEqual(container.network.hub.bindings, ["pad": fixture.serverId])
        XCTAssertNil(container.pads.types.typeFor("pad"), "reverted back to family DualSense")
        XCTAssertEqual(container.pads.perPcEmulation.remembered(slotId: "pad", connectionId: fixture.serverId), .dualSense)
        let reverted = await fixture.waitUntil { self.fixture.satellite.appliedControllers.first?["type"] as? Int == 2 }
        XCTAssertTrue(reverted, "re-PUT restores DualSense descriptor on satellite")
    }
}
