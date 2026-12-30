// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishCore

/// The play screen's link-lost guard, every state against every event.
final class PlayLinkGuardTests: XCTestCase {

    private struct Row {
        let state: PlayLinkGuardState
        let event: PlayLinkGuardEvent
        let next: PlayLinkGuardState
        let effect: PlayLinkGuardEffect
        let why: String

        init(
            _ state: PlayLinkGuardState,
            _ event: PlayLinkGuardEvent,
            _ next: PlayLinkGuardState,
            _ effect: PlayLinkGuardEffect,
            _ why: String
        ) {
            self.state = state
            self.event = event
            self.next = next
            self.effect = effect
            self.why = why
        }
    }

    private static let seenDown = PlayLinkGuardEvent.evaluated(linkUp: false)
    private static let seenUp = PlayLinkGuardEvent.evaluated(linkUp: true)
    private static let seenNoPlay = PlayLinkGuardEvent.evaluated(linkUp: nil)
    private static let elapsedDown = PlayLinkGuardEvent.graceElapsed(linkUp: false)
    private static let elapsedUp = PlayLinkGuardEvent.graceElapsed(linkUp: true)
    private static let elapsedNoPlay = PlayLinkGuardEvent.graceElapsed(linkUp: nil)

    private static let table: [Row] = [
        Row(.idle, seenDown, .grace, .startGrace, "a drop starts the grace"),
        Row(.grace, seenDown, .grace, .none, "a later look leaves the grace running"),
        Row(.lost, seenDown, .lost, .none, "a lost link stays lost while it is down"),
        Row(.idle, seenUp, .idle, .stopGrace, "a live link arms nothing"),
        Row(.grace, seenUp, .idle, .stopGrace, "the link coming back cancels the grace"),
        Row(.lost, seenUp, .idle, .stopGrace, "the link coming back takes the guard down"),
        Row(.idle, seenNoPlay, .idle, .stopGrace, "no play, no guard"),
        Row(.grace, seenNoPlay, .idle, .stopGrace, "play ending cancels the grace"),
        Row(.lost, seenNoPlay, .idle, .stopGrace, "play ending takes the guard down"),
        Row(.grace, elapsedDown, .lost, .stopGrace, "still away when the grace runs out"),
        Row(.grace, elapsedUp, .idle, .stopGrace, "back before anybody looked"),
        Row(.grace, elapsedNoPlay, .idle, .stopGrace, "play ended before anybody looked"),
        Row(.idle, elapsedDown, .idle, .stopGrace, "a stray tick only stops its timer"),
        Row(.idle, elapsedUp, .idle, .stopGrace, "a stray tick only stops its timer"),
        Row(.idle, elapsedNoPlay, .idle, .stopGrace, "a stray tick only stops its timer"),
        Row(.lost, elapsedDown, .lost, .stopGrace, "a stray tick only stops its timer"),
        Row(.lost, elapsedUp, .lost, .stopGrace, "only a look at the link takes the guard down"),
        Row(.lost, elapsedNoPlay, .lost, .stopGrace, "only a look at the link takes the guard down"),
        Row(.idle, .cancelled, .idle, .stopGrace, "nothing to cancel"),
        Row(.grace, .cancelled, .idle, .stopGrace, "a cancelled grace never raises the guard"),
        Row(.lost, .cancelled, .idle, .stopGrace, "cancelling takes the guard down")
    ]

    func testEveryStateTakesEveryEventAsTheTableSays() {
        for row in Self.table {
            let (next, effect) = reducePlayLinkGuard(row.state, row.event)
            XCTAssertEqual(next, row.next, "\(row.state) + \(row.event): \(row.why)")
            XCTAssertEqual(effect, row.effect, "\(row.state) + \(row.event): \(row.why)")
        }
    }

    func testTheTableLeavesNoStateAndEventOut() {
        let links: [Bool?] = [false, true, nil]
        let events = links.map(PlayLinkGuardEvent.evaluated) + links.map(PlayLinkGuardEvent.graceElapsed) + [.cancelled]
        for state in PlayLinkGuardState.allCases {
            for event in events {
                XCTAssertEqual(Self.table.count { $0.state == state && $0.event == event }, 1, "\(state) + \(event)")
            }
        }
        XCTAssertEqual(Self.table.count, PlayLinkGuardState.allCases.count * events.count)
    }

    func testAGraceStartsOnceHoweverOftenTheDroppedLinkIsLookedAt() {
        var state = PlayLinkGuardState.idle
        var starts = 0
        for _ in 0 ..< 5 {
            let step = reducePlayLinkGuard(state, .evaluated(linkUp: false))
            state = step.state
            starts += step.effect == .startGrace ? 1 : 0
        }
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(state, .grace)
    }
}
