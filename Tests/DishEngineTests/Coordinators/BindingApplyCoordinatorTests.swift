// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// A pad's binding run by the coordinator alone: a pad source, a pool with
/// no socket behind it, the routes it publishes and a budget fired by hand.
@MainActor
final class BindingApplyCoordinatorTests: XCTestCase {

    @MainActor
    private struct Rig {
        let pads: ControllerStack
        let network: NetworkStack
        let routes: PadRoutingCoordinator
        let binding: BindingApplyCoordinator
        let budget: ManualTicker
        let pad = SatelliteModelFixture.pad.id
    }

    private func makeRig() throws -> Rig {
        let defaults = try TestDefaults.fresh(self)
        let pads = ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad]), defaults: defaults)
        let network = TestNetwork.stack(defaults: defaults)
        let routes = PadRoutingCoordinator(pads: pads, network: network)
        let budget = ManualTicker()
        let binding = BindingApplyCoordinator(pads: pads, network: network, routes: routes, applyBudgetTicker: budget)
        return Rig(pads: pads, network: network, routes: routes, binding: binding, budget: budget)
    }

    func testARunWaitsForTheLinkReachesForThePCAndFailsWhenItsBudgetIsSpent() throws {
        let rig = try makeRig()
        var reachedFor: [String] = []
        var remembered: [String] = []
        rig.binding.wire { hooks in
            hooks.onConnect = { reachedFor.append($0) }
            hooks.onRememberPhysical = { remembered.append($0) }
        }
        let pc = rig.network.poolSatellite("den").id

        rig.binding.bind(slotId: rig.pad, to: pc)

        XCTAssertEqual(rig.binding.applyFact, ApplyFact(slotId: rig.pad, connectionId: pc, progress: .running(.binding)))
        XCTAssertEqual(reachedFor, [pc], "a PC without a session is reached for")
        XCTAssertEqual(remembered, [rig.pad])
        XCTAssertEqual(rig.budget.starts, [applyBudgetSeconds])
        XCTAssertEqual(rig.pads.perPcEmulation.remembered(slotId: rig.pad, connectionId: pc), .dualSense)

        rig.budget.fire()

        XCTAssertEqual(rig.binding.bindingProgress, .failed(.hostUnreachable))
        XCTAssertFalse(rig.budget.running)
        XCTAssertFalse(rig.binding.isWatchingApplyForTesting)
        XCTAssertEqual(rig.network.hub.bindings[rig.pad], pc, "the binding stands for when the PC answers")
    }

    func testTheHostsWordEndsTheRunItIsAbout() throws {
        let rig = try makeRig()
        let pc = rig.network.poolSatellite("den").id

        rig.binding.bind(slotId: rig.pad, to: pc)
        rig.binding.slotConfirmed(connectionId: "another", slotId: rig.pad)
        XCTAssertEqual(rig.binding.bindingProgress, .running(.binding), "another PC's word is not this run's")
        rig.binding.slotConfirmed(connectionId: pc, slotId: rig.pad)
        XCTAssertEqual(rig.binding.bindingProgress, .done)
        XCTAssertFalse(rig.budget.running)

        rig.binding.bind(slotId: rig.pad, to: pc)
        rig.binding.slotRefused(rig.pad)
        XCTAssertEqual(rig.binding.bindingProgress, .failed(.rejected))
        XCTAssertNil(rig.network.hub.bindings[rig.pad], "a refused pad is let go")
    }

    /// A run that failed is moot once the host carries the pad after all, or
    /// once the person reaches for the PC again: its word goes.
    func testAFailedRunsWordGoesWhenThePCCarriesThePadAfterAllOrIsReachedForAgain() throws {
        let rig = try makeRig()
        let pc = rig.network.poolSatellite("den").id

        rig.binding.bind(slotId: rig.pad, to: pc)
        rig.budget.fire()
        rig.binding.slotConfirmed(connectionId: "another", slotId: rig.pad)
        XCTAssertEqual(rig.binding.bindingProgress, .failed(.hostUnreachable), "another PC's word is not this run's")
        rig.binding.slotConfirmed(connectionId: pc, slotId: rig.pad)
        XCTAssertEqual(rig.binding.bindingProgress, .idle)

        rig.binding.bind(slotId: rig.pad, to: pc)
        rig.binding.slotRefused(rig.pad)
        rig.binding.dismissFailedApply(on: "another")
        XCTAssertEqual(rig.binding.bindingProgress, .failed(.rejected))
        rig.binding.dismissFailedApply(on: pc)
        XCTAssertEqual(rig.binding.bindingProgress, .idle)

        rig.binding.bind(slotId: rig.pad, to: pc)
        rig.binding.dismissFailedApply(on: pc)
        XCTAssertEqual(rig.binding.bindingProgress, .running(.binding), "a run under way keeps its word")
    }

    func testALinkThatFailsEndsOnlyTheRunWaitingForIt() throws {
        let rig = try makeRig()
        let pc = rig.network.poolSatellite("den").id
        rig.binding.bind(slotId: rig.pad, to: pc)

        rig.binding.handleLinkFailed(for: "another", failure: .noSharedKey)
        rig.binding.handleLinkFailed(for: pc, failure: .controllerNotApplied)
        XCTAssertEqual(rig.binding.bindingProgress, .running(.binding), "the pad's own refusal is the host's word, not the link's")
        rig.binding.handleLinkFailed(for: pc, failure: .noSharedKey)
        XCTAssertEqual(rig.binding.bindingProgress, .failed(.hostUnreachable))
    }

    func testAPadThatIsNotThereFailsAtOnce() throws {
        let rig = try makeRig()
        let pc = rig.network.poolSatellite("den").id

        rig.binding.bind(slotId: "unplugged", to: pc)

        XCTAssertEqual(rig.binding.bindingProgress, .failed(.padGone))
        XCTAssertNil(rig.network.hub.bindings["unplugged"])
        XCTAssertEqual(rig.budget.starts, [])
    }

    func testACancelledDraftPutsThePadsBindingAndTypeBackAsTheyWere() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den").id
        let office = rig.network.poolSatellite("office").id
        rig.binding.bind(slotId: rig.pad, to: den)
        rig.binding.slotConfirmed(connectionId: den, slotId: rig.pad)
        rig.pads.types.setType(.dualShock4, for: rig.pad)

        rig.binding.applyBindingDraft(slotId: rig.pad, connectionId: office, emulateAs: .xboxWireless)
        XCTAssertEqual(rig.network.hub.bindings[rig.pad], office)
        XCTAssertEqual(rig.pads.types.typeFor(rig.pad), .xboxWireless)
        XCTAssertEqual(rig.pads.perPcEmulation.remembered(slotId: rig.pad, connectionId: office), .xboxWireless)
        XCTAssertTrue(rig.binding.hasApplyRollbackForTesting)

        rig.binding.dismissApply()

        XCTAssertEqual(rig.binding.bindingProgress, .failed(.cancelled))
        XCTAssertEqual(rig.network.hub.bindings[rig.pad], den)
        XCTAssertEqual(rig.pads.types.typeFor(rig.pad), .dualShock4)
        XCTAssertNil(rig.pads.perPcEmulation.remembered(slotId: rig.pad, connectionId: office), "the PC that never took the pad forgets it")
        XCTAssertFalse(rig.binding.hasApplyRollbackForTesting)
    }

    func testACancelledFirstBindingLeavesThePadUnbound() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den").id

        rig.binding.applyBindingDraft(slotId: rig.pad, connectionId: den, emulateAs: .dualSense)
        XCTAssertNil(rig.pads.types.typeFor(rig.pad), "the pad's own family is no pick")
        rig.binding.dismissApply()

        XCTAssertNil(rig.network.hub.bindings[rig.pad])
        XCTAssertNil(rig.pads.perPcEmulation.remembered(slotId: rig.pad, connectionId: den))
    }

    func testARunThatEndedIsOnlyDismissed() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den").id
        rig.binding.bind(slotId: rig.pad, to: den)
        rig.budget.fire()

        rig.binding.dismissApply()

        XCTAssertEqual(rig.binding.bindingProgress, .idle)
        XCTAssertNil(rig.binding.applyFact)
        XCTAssertEqual(rig.network.hub.bindings[rig.pad], den, "dismissing a word takes nothing back")
    }

    func testUnbindingThePadOfARunEndsItAndForgettingItsPCDoesToo() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den").id

        rig.binding.bind(slotId: rig.pad, to: den)
        rig.binding.unbind(slotId: rig.pad)
        XCTAssertNil(rig.binding.applyFact)
        XCTAssertNil(rig.network.hub.bindings[rig.pad])
        XCTAssertFalse(rig.budget.running)

        rig.binding.bind(slotId: rig.pad, to: den)
        rig.binding.forgetApply(on: "another")
        XCTAssertNotNil(rig.binding.applyFact)
        rig.binding.forgetApply(on: den)
        XCTAssertNil(rig.binding.applyFact)
    }

    func testAutoBindingFillsOnlyTheSlotsThePCHasLeft() throws {
        let defaults = try TestDefaults.fresh(self)
        let second = ControllerSlot(id: "second", name: "Xbox Wireless Controller", family: .xbox)
        let pads = ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad, second]), defaults: defaults)
        let network = TestNetwork.stack(defaults: defaults)
        let routes = PadRoutingCoordinator(pads: pads, network: network)
        let binding = BindingApplyCoordinator(pads: pads, network: network, routes: routes, applyBudgetTicker: ManualTicker())
        let den = network.poolSatellite("den").id
        binding.wire { hooks in
            hooks.readPairedFacts = {
                [ConnectionFact(id: den, name: "Den PC", address: "", kind: .satellite, state: .offline(lastSeen: nil), maxControllers: 1)]
            }
        }

        let bound = binding.autoBindPhysicalControllersIfUnbound(to: den)

        XCTAssertEqual(bound, [SatelliteModelFixture.pad.id])
        XCTAssertNil(network.hub.bindings["second"])

        binding.undoAutoBoundControllers(bound)
        XCTAssertEqual(network.hub.bindings, [:])
    }

    func testPresentSlotsStandingDestinationAndLifecycleCallbacksWorkCleanly() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den").id
        XCTAssertTrue(rig.binding.presentSlotIds.contains(rig.pad))
        XCTAssertNil(rig.binding.standingDestination(slotId: rig.pad))

        rig.binding.bind(slotId: rig.pad, to: den)
        XCTAssertEqual(rig.binding.standingDestination(slotId: rig.pad)?.id, den)
        rig.binding.followAttachedPads()
        rig.binding.clientChanged()
    }
}
