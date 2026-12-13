// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import XCTest
@testable import Dish

/// Which way the window may turn, for each cover on each device (D-80):
/// iPhone unlocks portrait and both landscape orientations on every screen;
/// iPad follows the device all four ways on every screen.
final class ScreenOrientationTests: XCTestCase {

    private static let everyCover: [Cover?] = [nil, .setup(.firstRun), .setup(.addController), .setup(.guide)]
        + PlayScreen.allCases.map { .play($0) }

    func testOnAnIPhoneEveryScreenUnlocksPortraitAndLandscape() {
        for cover in Self.everyCover {
            XCTAssertEqual(screenOrientation(for: cover, idiom: .phone), .allButUpsideDown, String(describing: cover))
        }
    }

    func testOnAnIPadEveryScreenFollowsTheDevicePlayIncluded() {
        for cover in Self.everyCover {
            XCTAssertEqual(screenOrientation(for: cover, idiom: .pad), .any, String(describing: cover))
        }
    }
}
