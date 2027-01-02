// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// The link guard on its ticker: what `reducePlayLinkGuard` decides becomes a
/// five second grace and a published loss. The decisions themselves are
/// tabled in `DishCoreTests.PlayLinkGuardTests`.
@MainActor
final class PlayLinkGuardTests: XCTestCase {

    @MainActor
    private final class Link {
        var up: Bool? = false
    }

    func testADropWaitsFiveSecondsOnceAndThenTheLinkIsLost() {
        let ticker = ManualTicker()
        let guardian = PlayLinkGuard(ticker: ticker)
        let link = Link()

        guardian.evaluate { link.up }
        guardian.evaluate { link.up }
        XCTAssertEqual(ticker.starts, [playDisconnectGraceSeconds], "a second look does not start the grace again")
        XCTAssertFalse(guardian.lost.state)

        ticker.fire()
        XCTAssertTrue(guardian.lost.state)
        XCTAssertFalse(ticker.running)
    }

    func testTheLinkComingBackDuringTheGraceIsNeverLostAndTheNextDropWaitsAgain() {
        let ticker = ManualTicker()
        let guardian = PlayLinkGuard(ticker: ticker)
        let link = Link()
        guardian.evaluate { link.up }

        link.up = true
        guardian.evaluate { link.up }
        XCTAssertFalse(ticker.running)
        XCTAssertFalse(guardian.lost.state)

        link.up = false
        guardian.evaluate { link.up }
        XCTAssertEqual(ticker.starts.count, 2)
    }

    func testTheGraceAsksTheLinkAgainWhenItRunsOut() {
        let ticker = ManualTicker()
        let guardian = PlayLinkGuard(ticker: ticker)
        let link = Link()
        guardian.evaluate { link.up }

        link.up = true
        ticker.fire()

        XCTAssertFalse(guardian.lost.state, "the link was back when the grace ran out")
    }

    func testCancellingTakesTheGuardDown() {
        let ticker = ManualTicker()
        let guardian = PlayLinkGuard(ticker: ticker)
        let link = Link()
        guardian.evaluate { link.up }
        ticker.fire()
        XCTAssertTrue(guardian.lost.state)

        guardian.cancel()

        XCTAssertFalse(guardian.lost.state)
        guardian.evaluate { link.up }
        XCTAssertTrue(ticker.running, "a drop after a cancel waits its own grace")
    }
}
