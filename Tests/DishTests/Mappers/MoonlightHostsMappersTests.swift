// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

/// Shared Moonlight inline control helpers (app picker, host actions, PIN card)
/// consumed by unified `ControllerPage` binding controls.
final class MoonlightHostsMappersTests: XCTestCase {

    private let pc = MoonlightHost(name: "PC", address: "10.0.0.5", uniqueId: "abc")

    private func summary(_ live: LinkState, bound: [String] = []) -> ConnectionSummary {
        ConnectionSummary(id: pc.id, name: "PC", address: "10.0.0.5", live: live, kind: .moonlight, boundSlotIds: bound)
    }

    func testAKnownHostsActionsFollowItsSessionAndWaitOutAPairing() {
        var facts = MoonlightFacts(hosts: [summary(.ready)], phases: [pc.id: .failed(.appAlreadyRunning)])
        let actions = moonlightActions(summary(.ready), phase: .failed(.appAlreadyRunning), host: "PC", enabled: true)
        XCTAssertEqual(actions.map(\.kind), [.quitApp, .retry])
        XCTAssertEqual(actions.map(\.title), ["Close the app on PC", "Retry"])
        XCTAssertEqual(actions.map(\.enabled), [true, true])

        facts.pairingInFlight = [pc.id]
        let disabled = moonlightActions(
            summary(.ready),
            phase: .failed(.appAlreadyRunning),
            host: "PC",
            enabled: !facts.pairingInFlight.contains(pc.id)
        )
        XCTAssertEqual(disabled.map(\.enabled), [false, false], "nothing runs while a pairing is in flight")
    }

    func testTheAppPickerListsAutoThenEachAppAndNotesWhatAutoStarts() throws {
        var facts = MoonlightFacts(hosts: [summary(.ready)])
        facts.apps = [pc.id: [
            MoonlightApp(id: "1", title: "Desktop", hdrSupported: false),
            MoonlightApp(id: "2", title: "", hdrSupported: false)
        ]]
        let picker = try XCTUnwrap(appPicker(pc.id, host: "PC", facts: facts))
        XCTAssertEqual(picker.label, "App")
        XCTAssertEqual(
            picker.options,
            [AppOption(id: "", title: "Auto"), AppOption(id: "1", title: "Desktop"), AppOption(id: "2", title: "2")]
        )
        XCTAssertEqual(picker.selection, "")
        XCTAssertEqual(picker.note, "Without a pick, Dish starts whatever PC lists first.")
        facts.pickedApps = [pc.id: "1"]
        let picked = try XCTUnwrap(appPicker(pc.id, host: "PC", facts: facts))
        XCTAssertEqual(picked.selection, "1")
        XCTAssertNil(picked.note)
    }

    func testAHostWhoseProbeListedNoAppsHasNoPicker() {
        XCTAssertNil(appPicker(pc.id, host: "PC", facts: MoonlightFacts(apps: [pc.id: []])))
        XCTAssertNil(appPicker(pc.id, host: "PC", facts: MoonlightFacts()))
    }

    func testThePinShowsOnlyForTheHostThatMintedIt() {
        let prompt = MoonlightPinPrompt(host: pc, pin: "0451")
        XCTAssertEqual(
            pinCard(on: pc.id, prompt),
            MoonlightPinCardState(
                title: "Pair with PC",
                cells: ["0", "4", "5", "1"],
                prompt: "Type 0451 into the Moonlight or Sunshine page on PC.",
                waiting: "Waiting for the host to accept the PIN",
                cancel: "Cancel",
                newCode: "New code"
            )
        )
        XCTAssertNil(pinCard(on: "moonlight:other", prompt), "another host's row shows no card")
    }
}
