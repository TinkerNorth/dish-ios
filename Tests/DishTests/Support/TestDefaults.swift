// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// A test's own `UserDefaults`: a suite no other test and no other run
/// shares, removed when the test ends. The one place a test target opens a
/// suite; each test target carries this file word for word
/// (`TestIsolationTests`).
enum TestDefaults {
    static func fresh(_ test: XCTestCase) throws -> UserDefaults {
        try suite(test).defaults
    }

    /// The suite with its name, for a test that hands the name on, or whose
    /// own teardown still writes and removes the suite once more after it.
    static func suite(_ test: XCTestCase) throws -> (name: String, defaults: UserDefaults) {
        let name = "com.tinkernorth.dish.ios.tests.\(UUID().uuidString)"
        test.addTeardownBlock { remove(name) }
        return try (name, XCTUnwrap(UserDefaults(suiteName: name)))
    }

    static func remove(_ name: String?) {
        guard let name else { return }
        UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
    }
}
