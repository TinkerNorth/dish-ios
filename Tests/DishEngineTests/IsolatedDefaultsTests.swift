// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest
@testable import DishEngine

/// The defaults a container or a preview keeps apart from the app's own.
final class IsolatedDefaultsTests: XCTestCase {

    func testANamedSuiteKeepsItsValuesApartFromTheStandardDefaults() throws {
        let suite = "com.tinkernorth.dish.ios.tests.isolated.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        UserDefaults.isolated(suite: suite).set("kept", forKey: "probe")

        XCTAssertEqual(try XCTUnwrap(UserDefaults(suiteName: suite)).string(forKey: "probe"), "kept")
        XCTAssertNil(UserDefaults().string(forKey: "probe"))
    }
}
