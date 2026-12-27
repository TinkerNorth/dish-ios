// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI
import XCTest
@testable import Dish

/// C5, the low-power dim: its words, the clock from the shell's facts, and
/// the session card the accessory's own line fills.
final class DimMappersTests: XCTestCase {

    private let living = DestinationFact(name: "Living Room PC", health: .online)

    func testTheDimWordsItsEyebrowItsWakeAndItsFootnote() {
        let state = dimCoverState(facts: FactsFixture.shell())
        XCTAssertEqual(state.eyebrow, "Low power")
        XCTAssertEqual(state.wake, "Tap to wake")
        XCTAssertEqual(state.footnote, "Streaming continues while dimmed. Keep Dish open: iOS pauses apps you leave.")
    }

    func testTheClockIsTheShellsNowInHoursAndMinutes() {
        let state = dimCoverState(facts: FactsFixture.shell())
        XCTAssertEqual(state.clock, FactsFixture.now.formatted(date: .omitted, time: .shortened))
        XCTAssertFalse(state.clock.isEmpty)
    }

    func testWithNoSessionThereIsNoCard() {
        XCTAssertNil(dimCoverState(facts: FactsFixture.shell()).card)
    }

    func testTheCardCarriesTheAccessorysLineInWarmOledMonochrome() {
        let card = dimCoverState(facts: FactsFixture.shell(session: FactsFixture.streaming())).card
        XCTAssertEqual(card?.pcName, "Living Room PC")
        XCTAssertEqual(card?.line, "Streaming · 3 pads · 4 ms")
        XCTAssertEqual(card?.dot, DishTheme.dimText)
        XCTAssertEqual(card?.lineColor, DishTheme.dimText)
    }

    func testAStoppedSessionTurnsTheCardToTheError() {
        let card = dimCoverState(facts: FactsFixture.shell(session: FactsFixture.stopped)).card
        XCTAssertEqual(card?.line, "Stopped responding")
        XCTAssertEqual(card?.dot, DishTheme.error)
        XCTAssertEqual(card?.lineColor, DishTheme.error)
    }

    func testAPCBeingBroughtBackKeepsOledWarmMonochrome() {
        let card = dimCoverState(facts: FactsFixture.shell(session: FactsFixture.reconnecting)).card
        XCTAssertEqual(card?.line, "Connecting…")
        XCTAssertEqual(card?.dot, DishTheme.dimText)
        XCTAssertEqual(card?.lineColor, DishTheme.dimText)
    }

    func testDimStateCarriesHaltonDriftAndWakeHintFade() {
        let initial = dimCoverState(session: nil, controllers: [], now: FactsFixture.now, drift: .initial)
        XCTAssertEqual(initial.driftX, 0)
        XCTAssertEqual(initial.driftY, 0)
        XCTAssertEqual(initial.wakeHintOpacity, 1.0, accuracy: 0.001)

        let faded = dimCoverState(session: nil, controllers: [], now: FactsFixture.now, drift: .at(step: 5))
        XCTAssertNotEqual(faded.driftX, 0)
        XCTAssertEqual(faded.wakeHintOpacity, 0.0, accuracy: 0.001)
    }

    func testTheCardListsTheBoundControllersThatReportALevel() {
        let controllers = [
            ControllerFact(id: "ds", name: "DualSense", link: .usbC, batteryPercent: 84, destination: living),
            ControllerFact(id: "xbox", name: "Xbox Wireless", link: .bluetooth, batteryPercent: 41, destination: living),
            ControllerFact(id: "loose", name: "Loose pad", link: .bluetooth, batteryPercent: 90, destination: nil),
            ControllerFact(id: "on-screen", name: "", link: .onScreen, batteryPercent: nil, destination: living)
        ]
        let card = dimCoverState(facts: FactsFixture.shell(controllers: controllers, session: FactsFixture.streaming())).card
        XCTAssertEqual(card?.pads, [
            DimPadRow(id: "ds", name: "DualSense", battery: "84%"),
            DimPadRow(id: "xbox", name: "Xbox Wireless", battery: "41%")
        ])
    }

    func testMultiPcSessionsActivateMultiBranchAndCompactHeightFlag() {
        let pcA = SessionFact(id: "a", pcName: "Living Room PC", pads: 2, latencyMs: 4, phase: .streaming)
        let pcB = SessionFact(id: "b", pcName: "Office PC", pads: 1, latencyMs: 7, phase: .streaming)
        let state = dimCoverState(sessions: [pcA, pcB], controllers: [], now: FactsFixture.now, compactHeight: true)
        XCTAssertTrue(state.compactHeight)
        XCTAssertEqual(state.card?.pcName, "2 PCs")
        XCTAssertEqual(state.card?.line, "Streaming · 3 pads · 7 ms")
        XCTAssertEqual(state.card?.dot, DishTheme.dimText)
    }
}
