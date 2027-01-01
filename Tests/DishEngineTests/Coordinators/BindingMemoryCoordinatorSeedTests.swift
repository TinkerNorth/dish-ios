// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// The draft the coordinator hands a binding page (`BindingDraftSeedTests`
/// has how it is decided): over the pad's row and the paired PCs as they are
/// when it is asked for, and the pad types remembered per PC.
@MainActor
final class BindingMemoryCoordinatorSeedTests: XCTestCase {

    func testADraftIsMadeOfTheFactsOfThatMomentAndTheTypesRememberedPerPC() throws {
        let defaults = try TestDefaults.fresh(self)
        let pads = ControllerStack(source: FakeControllerSource(slots: []), defaults: defaults)
        let network = TestNetwork.stack(defaults: defaults)
        let routes = PadRoutingCoordinator(pads: pads, network: network)
        let binding = BindingApplyCoordinator(pads: pads, network: network, routes: routes, applyBudgetTicker: ManualTicker())
        let memory = BindingMemoryCoordinator(pads: pads, network: network, binding: binding)
        XCTAssertNil(memory.unifiedBindingDraftSeed(slotId: "pad", preselectedPcId: "office").destinationId, "no PC is known yet")

        memory.readControllerFacts = {
            ["other", "pad"].map {
                ControllerFact(
                    id: $0,
                    name: $0,
                    link: .bluetooth,
                    batteryPercent: nil,
                    destination: DestinationFact(id: "den", name: "Den PC", health: .online),
                    emulateAs: $0 == "pad" ? .dualSense : .xboxWireless
                )
            }
        }
        memory.readPairedFacts = {
            ["den", "office"].map {
                ConnectionFact(id: $0, name: $0, address: "", kind: .satellite, state: .online(latencyMs: 3, controllers: 1))
            }
        }
        pads.perPcEmulation.remember(.switchPro, slotId: "pad", connectionId: "office")
        pads.perPcEmulation.remember(.dualShock4, slotId: "other", connectionId: "office")

        XCTAssertEqual(
            memory.unifiedBindingDraftSeed(slotId: "pad", preselectedPcId: nil),
            BindingDraftSeed(destinationId: "den", emulateAs: .dualSense, hostEmulateType: nil)
        )
        let onOffice = BindingDraftSeed(destinationId: "office", emulateAs: .switchPro, hostEmulateType: nil)
        XCTAssertEqual(memory.unifiedBindingDraftSeed(slotId: "pad", preselectedPcId: "office"), onOffice)
        XCTAssertEqual(memory.bindingDraft(slotId: "pad", picking: "office", keeping: .dualSense), onOffice)
        XCTAssertEqual(memory.rememberedEmulations(slotId: "pad"), ["office": .switchPro])
    }
}
