// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishCore

/// Two small decisions of the play and connections coordinators, each as its
/// whole table.
final class CustomConnectRouteAndMouseAimTests: XCTestCase {

    func testANamedProtocolIsItsOwnRouteAndNoneLeavesItToTheProbe() {
        XCTAssertEqual(customConnectRoute(forced: .satellite), .satellite)
        XCTAssertEqual(customConnectRoute(forced: .moonlight), .moonlight(.moonlight))
        XCTAssertEqual(customConnectRoute(forced: .punktfunk), .moonlight(.punktfunk))
        XCTAssertNil(customConnectRoute(forced: nil))
        XCTAssertEqual(HostProtocolKind.allCases.count, 3, "a new protocol needs its row here")
    }

    func testTheProbesWinnerIsTheRouteAndAHostThatDidNotAnswerIsTriedAsASatellite() {
        XCTAssertEqual(customConnectRoute(probed: .satellite), .satellite)
        XCTAssertEqual(customConnectRoute(probed: .moonlight), .moonlight(.moonlight))
        XCTAssertEqual(customConnectRoute(probed: .punktfunk), .moonlight(.punktfunk))
        XCTAssertEqual(customConnectRoute(probed: nil), .satellite)
    }

    func testTheMouseGoesToAProtocolFivePCsOwnPointerWhateverIsBound() {
        XCTAssertEqual(resolveMouseAim(speaksProtocol5: true, boundPads: []), .sessionPointer)
        XCTAssertEqual(resolveMouseAim(speaksProtocol5: true, boundPads: [("pad", false), ("ds", true)]), .sessionPointer)
    }

    func testOnAnOlderPCTheMouseGoesThroughABoundPadPreferringOneWithoutATouchpad() {
        func aim(_ pads: [(id: String, hasTouchpad: Bool)]) -> MouseAim {
            resolveMouseAim(speaksProtocol5: false, boundPads: pads)
        }
        XCTAssertEqual(aim([("ds", true), ("xbox", false)]), .pad("xbox"))
        XCTAssertEqual(aim([("xbox", false), ("other", false)]), .pad("xbox"))
        XCTAssertEqual(aim([("ds", true), ("edge", true)]), .pad("ds"), "any bound pad beats none")
        XCTAssertEqual(aim([]), .sessionPointer, "with no pad bound the PC is aimed at itself")
    }
}
