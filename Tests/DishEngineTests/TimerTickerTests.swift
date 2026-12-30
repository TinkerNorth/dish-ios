// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest
@testable import DishEngine

/// The production ticker's timer: it leaves the run loop when the ticker
/// stops, restarts or is released, and the timers a person can outlast with a
/// finger on a list run in the common modes.
@MainActor
final class TimerTickerTests: XCTestCase {

    func testAStoppedOrRestartedTickerInvalidatesTheTimerItHad() throws {
        let ticker = TimerTicker()
        ticker.start(every: 60) {}
        let first = try XCTUnwrap(ticker.scheduledTimerForTesting)
        XCTAssertTrue(first.isValid)

        ticker.start(every: 30) {}
        let second = try XCTUnwrap(ticker.scheduledTimerForTesting)
        XCTAssertFalse(first.isValid, "a restart replaces the timer")
        XCTAssertTrue(second.isValid)

        ticker.stop()
        XCTAssertFalse(second.isValid)
        XCTAssertNil(ticker.scheduledTimerForTesting)
    }

    func testAReleasedTickerTakesItsTimerOffTheRunLoop() throws {
        var ticker: TimerTicker? = TimerTicker(mode: .common)
        ticker?.start(every: 60) {}
        let timer = try XCTUnwrap(ticker?.scheduledTimerForTesting)
        XCTAssertTrue(timer.isValid)

        ticker = nil

        XCTAssertFalse(timer.isValid, "a ticker nobody holds must not keep firing")
    }

    /// On main these three waited in a task, which a tracking scroll view
    /// does not pause; a timer in the default mode would be.
    func testTheApplyBudgetThePlayGraceAndTheDebounceRunWhileAScrollViewTracks() throws {
        let seams = AppContainerSeams()
        for ticker in [seams.applyBudgetTicker, seams.playGraceTicker, seams.streamDebounceTicker] {
            XCTAssertEqual(try XCTUnwrap(ticker as? TimerTicker).mode, .common)
        }
    }

    /// The screen's watches, the cast poll, the reconnect backoff and the
    /// approval poll waited in tasks too, so the tickers made for them do the same.
    func testTheControlPlanesWaitsRunWhileAScrollViewTracks() throws {
        let seams = AppContainerSeams()
        XCTAssertEqual(try XCTUnwrap(seams.makeTicker() as? TimerTicker).mode, .common)
        XCTAssertFalse(seams.makeTicker() === seams.makeTicker(), "each wait keeps its own time")
    }

    /// The bar's rows scroll under a finger and every scroll re-arms the four
    /// seconds: in the default mode they cannot run out while a row still moves.
    func testTheOverlaysAutoHideWaitsWhileAFingerMovesTheBar() throws {
        XCTAssertEqual(try XCTUnwrap(AppContainerSeams().overlayTicker as? TimerTicker).mode, .default)
    }
}
