// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest
@testable import DishEngine

/// The defaults a container or a preview keeps apart from the app's own.
final class IsolatedDefaultsTests: XCTestCase {

    func testANamedSuiteKeepsItsValuesUnderItsNameAndApartFromEveryOther() throws {
        let kept = try TestDefaults.suite(self).name
        let other = try TestDefaults.suite(self).name

        UserDefaults.isolated(suite: kept).set("kept", forKey: "probe")

        XCTAssertEqual(UserDefaults.isolated(suite: kept).string(forKey: "probe"), "kept")
        XCTAssertNil(UserDefaults.isolated(suite: other).string(forKey: "probe"), "two suites are two stores, so neither is the app's own")
    }
}
