// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Which PC and which pad type the binding page opens with, and what its
/// draft becomes when another PC is picked.
final class BindingDraftSeedTests: XCTestCase {

    private let slot = "pad"

    private func pad(
        on destination: String? = nil,
        as type: EmulatedPad = .dualSense,
        host: HostEmulationFact? = nil
    ) -> ControllerFact {
        ControllerFact(
            id: slot,
            name: "DualSense",
            link: .bluetooth,
            batteryPercent: nil,
            destination: destination.map { DestinationFact(id: $0, name: $0, health: .online) },
            emulateAs: type,
            hostEmulation: host
        )
    }

    private func pc(
        _ id: String,
        _ state: ConnectionState = .online(latencyMs: 3, controllers: 0),
        holding slots: [String] = [],
        others: Int = 0,
        room: Int = 4
    ) -> ConnectionFact {
        ConnectionFact(
            id: id,
            name: id,
            address: "192.168.1.50",
            kind: .satellite,
            state: state,
            boundControllerIds: slots,
            maxControllers: room,
            otherSlots: others
        )
    }

    private func facts(
        _ controller: ControllerFact?,
        _ paired: [ConnectionFact] = [],
        remembered: [String: EmulatedPad] = [:]
    ) -> BindingDraftFacts {
        BindingDraftFacts(slotId: slot, controller: controller, paired: paired, remembered: remembered)
    }

    private func seed(_ destination: String?, _ type: EmulatedPad, host: Int? = nil) -> BindingDraftSeed {
        BindingDraftSeed(destinationId: destination, emulateAs: type, hostEmulateType: host)
    }

    // MARK: - Opening

    func testThePageOpensOnThePCItWasOpenedForWithTheTypeRememberedThere() {
        let paired = [pc("den", holding: [slot]), pc("office")]
        let remembered = facts(pad(on: "den"), paired, remembered: ["office": .switchPro])
        XCTAssertEqual(remembered.opening(preselecting: "office"), seed("office", .switchPro))
        XCTAssertEqual(
            facts(pad(on: "den"), paired).opening(preselecting: "office"),
            seed("office", .dualSense),
            "nothing remembered: the pad's own"
        )
    }

    func testAPCThatCannotTakeThePadIsNotOpenedOn() {
        let bound = pad(on: "den")
        let den = pc("den", holding: [slot])
        for (why, office) in [
            ("it asks to be paired again", pc("office", .needsPairing)),
            ("its slots are this device's pads", pc("office", holding: ["a", "b"], room: 2)),
            ("its slots are other devices' pads", pc("office", holding: ["a"], others: 1, room: 2))
        ] {
            XCTAssertEqual(facts(bound, [den, office]).opening(preselecting: "office"), seed("den", .dualSense), why)
        }
        XCTAssertEqual(facts(bound, [den]).opening(preselecting: "gone"), seed("den", .dualSense))
    }

    func testAFullPCThatHoldsThePadCanStillBeOpenedOn() {
        let den = pc("den", holding: [slot, "other"], room: 2)
        let bound = pad(on: "den", host: HostEmulationFact(type: 2, isOverride: true))
        XCTAssertEqual(
            facts(bound, [den], remembered: ["den": .xboxWireless]).opening(preselecting: "den"),
            seed("den", .xboxWireless, host: 2)
        )
    }

    func testABoundPadOpensOnItsOwnPCWithItsOwnTypeAndTheOverrideThePersonPicked() {
        let remembered: [String: EmulatedPad] = ["den": .switchPro]
        for (host, expected) in [
            (HostEmulationFact(type: 3, isOverride: true), 3),
            (HostEmulationFact(type: 3, isOverride: false), nil),
            (nil, nil)
        ] as [(HostEmulationFact?, Int?)] {
            let opened = facts(pad(on: "den", host: host), [pc("den", holding: [slot])], remembered: remembered).opening(preselecting: nil)
            XCTAssertEqual(opened, seed("den", .dualSense, host: expected))
        }
    }

    func testAnUnboundPadOpensOnTheOnePCThatCanBeMeant() {
        let on = ConnectionState.online(latencyMs: 3, controllers: 0)
        let off = ConnectionState.offline(lastSeen: nil)
        let table: [(String, [ConnectionFact], String?)] = [
            ("no PC", [], nil),
            ("one that answers", [pc("den", on)], "den"),
            ("one that answers badly", [pc("den", .unsteady(latencyMs: 90, controllers: 0))], "den"),
            ("two that answer", [pc("den", on), pc("office", on)], nil),
            ("one that answers beside one that does not", [pc("den", off), pc("office", on)], "office"),
            ("one that does not answer", [pc("den", off)], "den"),
            ("one being reached", [pc("den", .connecting)], "den"),
            ("two that do not answer", [pc("den", off), pc("office", .connecting)], nil),
            ("one that asks to be paired", [pc("den", .needsPairing)], nil),
            ("one that is full", [pc("den", on, others: 4)], nil)
        ]
        for (what, paired, expected) in table {
            XCTAssertEqual(facts(pad(), paired).opening(preselecting: nil), seed(expected, .dualSense), what)
        }
        let known = facts(pad(), [pc("den", on)], remembered: ["den": .switchPro])
        XCTAssertEqual(known.opening(preselecting: nil), seed("den", .switchPro), "with the type remembered there")
    }

    func testAPadDishDoesNotListOpensAsTheOnScreenPadDoes() {
        XCTAssertEqual(facts(nil).opening(preselecting: nil), seed(nil, InputKind.onScreen.defaultEmulation))
    }

    // MARK: - Picking another PC

    func testAPickedPCBringsTheTypeRememberedThereElseTheDraftKeepsItsOwn() {
        let known = facts(pad(on: "den"), remembered: ["office": .switchPro])
        XCTAssertEqual(known.draft(on: "office", keeping: .dualShock4), seed("office", .switchPro))
        XCTAssertEqual(known.draft(on: "attic", keeping: .dualShock4), seed("attic", .dualShock4))
    }

    func testTheHostsOverrideStandsOnlyOnThePCThePadIsBoundTo() {
        let bound = facts(pad(on: "host", host: HostEmulationFact(type: 2, isOverride: true)))
        XCTAssertEqual(bound.draft(on: "host", keeping: .dualSense), seed("host", .dualSense, host: 2))
        XCTAssertEqual(bound.draft(on: "office", keeping: .dualSense), seed("office", .dualSense))
        let unpicked = facts(pad(on: "host", host: HostEmulationFact(type: 2, isOverride: false)))
        XCTAssertEqual(unpicked.draft(on: "host", keeping: .dualSense), seed("host", .dualSense), "the host's own type is no pick")
    }
}
