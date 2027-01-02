// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// Which names `FactUseSweep` follows, for how long, and what it calls a
/// decision: each on a few lines of a view, by the line that decides.
final class FactUseSweepTests: XCTestCase {

    private func decidingLines(_ source: String) throws -> [Int] {
        try FactUseSweep.decisions(
            in: source,
            stores: ["store"],
            factTypes: ["PadFact", "PageFacts"],
            enumFactTypes: ["SteamStatus"]
        ).map(\.line)
    }

    private func assert(_ cases: [(what: String, source: String)], decide: Bool, line: UInt = #line) throws {
        for (what, source) in cases {
            XCTAssertEqual(try !decidingLines(source).isEmpty, decide, what, line: line)
        }
    }

    func testEveryFormOfADecisionOnAStoresFactIsFound() throws {
        try assert([
            ("if", "if store.scanning {"),
            ("guard", "guard let name = store.name else { return }"),
            ("while", "while store.busy {"),
            ("switch", "switch store.shelf {"),
            ("where", "case let .row(id) where store.rows.contains(id):"),
            ("a condition on its second line", "guard ready,\n      store.scanning else { return }"),
            ("a fact handed to a mapper in the condition", "if let state = state(of: store.session) {"),
            ("ternary", "Text(store.scanning ? a : b)"),
            ("ternary on a comparison", "Text(store.mode == .off ? a : b)"),
            ("comparison", ".disabled(store.mode == .off)"),
            ("comparison, the fact last", "let bound = id == store.boundId"),
            ("lookup", "ForEach(store.rows.filter(\\.visible)) { row in }"),
            ("lookup of one", "let pad = store.pads.first { $0.id == id }"),
            ("a part of an answer", "let denied = store.gate(for: id).hosts.isEmpty")
        ], decide: true)
    }

    func testReadingHandingOnAndAskingTheEngineAreNoDecision() throws {
        try assert([
            ("a fact drawn", "Text(store.name)"),
            ("a fact handed to a mapper", "let state = pageState(facts: store.facts, now: store.clockNow)"),
            ("an intent", "store.connect(id)"),
            ("what the engine answers", "guard store.takes(id) else { return }"),
            ("an answer that is asked for with a fact", "guard connected, store.hides(pad: id) else { return }"),
            ("a mapper's state", "let state = pageState(facts: store.facts)\nif state.scanning {\nText(state.busy ? a : b)"),
            ("a switch turned over", "store.setMotion(!store.motion)"),
            ("another thing with the store's letters", "if restore.scanning {"),
            ("a word in a comment", "// if store.scanning {"),
            ("a word in a string", "Text(\"if store.scanning ? a : b\")")
        ], decide: false)
    }

    func testAFactIsFollowedThroughALocal() throws {
        try assert([
            ("a fact's part", "let facts = store.facts\nif facts.scanning {"),
            ("a part of a part", "let facts = store.facts\nlet pads = facts.pads\nlet none = pads.isEmpty"),
            ("a value that decides by itself", "let scanning = store.scanning\nif scanning {"),
            ("and turned over", "let scanning = store.scanning\nif let toast, !scanning {"),
            ("and in a ternary", "let scanning = store.scanning\n.opacity(scanning ? 0 : 1)"),
            ("and compared", "let mode = store.mode\nlet off = mode == .off"),
            ("a part of an answer", "let gate = store.gate(for: id)\nText(gate.open ? a : b)"),
            ("renamed", "let facts = store.facts\nlet same = facts\nswitch same.shelf {"),
            ("unwrapped", "guard let pad = store.pad else { return }\n.disabled(pad.charging == true)"),
            ("an element", "ForEach(store.pads) { pad in\nif let battery = pad.battery {"),
            ("an element of a local's list", "let facts = store.facts\nForEach(facts.pads, id: \\.id) { pad in\nText(pad.on ? a : b)"),
            ("a loop's item", "let pads = store.pads\nfor pad in pads {\nif pad.on {")
        ], decide: true)
    }

    func testAnAnswerInALocalPassesWhenItIsReadWhole() throws {
        try assert([
            ("the engine said no", "let moved = store.move(id)\nif moved {"),
            ("and by another name", "guard let next = store.move(id) else { return }\nif next != id {")
        ], decide: false)
    }

    func testAFactIsFollowedThroughAParameterAndAProperty() throws {
        try assert([
            ("a parameter", "func row(_ pad: PadFact) -> some View {\nText(pad.on ? a : b)\n}"),
            ("a labelled one", "func row(for pad: PadFact?) -> some View {\nif let battery = pad?.battery {\n}\n}"),
            ("a list", "func rows(pads: [PadFact]) -> some View {\nif pads.isEmpty {\n}\n}"),
            ("a property", "struct Row: View {\nlet pad: PadFact\nvar body: some View {\nif pad.on {\n}\n}\n}"),
            ("unwrapped under its own name", "func row(_ pad: PadFact?) {\nif let pad {\nText(pad.on ? a : b)\n}\n}")
        ], decide: true)
        try assert([
            ("a type of another name", "func row(_ pad: PadFactory) {\nif pad.on {\n}\n}"),
            ("a closure that takes one", "let open: (PadFact) -> Void\nif open.on {")
        ], decide: false)
    }

    func testANameEndsWithItsBlockAndALaterOneHidesIt() throws {
        XCTAssertEqual(
            try decidingLines("func a(pad: PadFact) {\nif pad.on {\n}\n}\nfunc b(pad: PadState) {\nif pad.on {\n}\n}"),
            [2],
            "a parameter of another function"
        )
        XCTAssertEqual(
            try decidingLines("func a() {\nlet pad = store.pad\n}\nfunc b() {\nif pad.on {\n}\n}"),
            [],
            "a local of another function"
        )
        XCTAssertEqual(
            try decidingLines("let pad = store.pad\nfunc a() {\nlet pad = padState(store.pad)\nif pad.on {\n}\n}\nif pad.on {"),
            [7],
            "a local of the same name, and the fact again after its block"
        )
        XCTAssertEqual(
            try decidingLines("let pad = store.pad\nForEach(rows) { pad in\nif pad.on {\n}\n}\nif pad.on {"),
            [6],
            "a closure's parameter"
        )
    }

    func testAnEnumReadModelIsFollowedThroughAParameterAndAProperty() throws {
        try assert([
            ("enum comparison", "func row(steam: SteamStatus) -> some View {\nToggle(isOn: steam != .off)\n}"),
            ("enum switch", "func row(steam: SteamStatus) -> some View {\nswitch steam {\ncase .off: EmptyView()\n}\n}"),
            ("enum property", "struct Row: View {\nlet steam: SteamStatus\nvar body: some View {\nText(steam == .off ? a : b)\n}\n}")
        ], decide: true)
        try assert([
            ("enum handed to mapper", "func row(steam: SteamStatus) -> some View {\nlet on = steamEnabled(steam)\nText(on ? a : b)\n}")
        ], decide: false)
    }

    func testTheReadModelsAreTheFactsTypesAndWhatTheStoresVend() throws {
        let models = try FactUseSweep.readModels()
        XCTAssertTrue(models.structs.isSuperset(of: ["ConnectionFact", "ControllersFacts", "ForwardingFlags", "SetupState"]))
        XCTAssertTrue(models.enums.isSuperset(of: ["SteamBluetoothStatus", "TelemetryHudMode", "LocalNetworkStatus"]))
        XCTAssertTrue(models.all.isDisjoint(with: ["ScreenEventEnvelope", "ConnectionRowAction", "String", "Date"]))
    }
}
