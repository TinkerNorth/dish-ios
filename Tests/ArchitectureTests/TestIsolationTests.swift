// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// A test keeps to itself: its `UserDefaults` is a suite of its own, made by
/// `TestDefaults` and removed when the test ends, never the defaults of the
/// process that runs it. A suite a test opens by hand and forgets is a file
/// left on the machine of whoever ran the tests.
final class TestIsolationTests: XCTestCase {
    private static let helperSuffix = "/Support/TestDefaults.swift"
    private static let opensASuite = #"\bUserDefaults\s*\(\s*suiteName\b"#
    private static let standardDefaults = #"\bUserDefaults\s*\.\s*standard\b|\bUserDefaults\s*\(\s*\)"#

    private static func places(of pattern: String, in sources: [(path: String, text: String)]) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        return sources.flatMap { path, text -> [String] in
            let code = SwiftLexStripper.strip(text)
            return regex.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap { match in
                Range(match.range, in: code).map { range in
                    "\(path):\(code[..<range.lowerBound].count { $0 == "\n" } + 1)"
                }
            }
        }
    }

    private static func testSources() throws -> [(path: String, text: String)] {
        try ["Tests", "App/UITests", "AppTV/UITests"]
            .flatMap(RepoFiles.swiftFiles(under:))
            .map { try ($0, RepoFiles.read($0)) }
    }

    func testATestOpensASuiteOnlyThroughTestDefaults() throws {
        let sources = try Self.testSources()
        XCTAssertGreaterThan(sources.count, 100, "the scan must read the test targets")
        let outside = try Self.places(of: Self.opensASuite, in: sources.filter { !$0.path.hasSuffix(Self.helperSuffix) })
        XCTAssertEqual(outside, [], "make a test's defaults with TestDefaults.fresh(self): it removes the suite when the test ends")
    }

    func testNoTestReadsOrWritesTheStandardDefaults() throws {
        XCTAssertEqual(
            try Self.places(of: Self.standardDefaults, in: Self.testSources()),
            [],
            "the standard defaults belong to the process that runs the tests, and what a test writes there stays"
        )
    }

    func testEveryTestTargetCarriesTheSameHelperAndItRemovesWhatItMakes() throws {
        let helpers = try Self.testSources().filter { $0.path.hasSuffix(Self.helperSuffix) }
        XCTAssertEqual(
            helpers.map(\.path),
            ["DishEngineTests", "DishTVTests", "DishTests"].map { "Tests/\($0)\(Self.helperSuffix)" },
            "a test target that needs defaults carries the helper, and no other file opens a suite"
        )
        XCTAssertEqual(Set(helpers.map(\.text)).count, 1, "the helper is one text in every test target")
        let helper = try XCTUnwrap(helpers.first).text
        let opened = try Self.places(of: Self.opensASuite, in: [("helper", helper)])
        XCTAssertEqual(opened.count, 2, "it opens the suite, and once more to remove it")
        XCTAssertTrue(helper.contains("addTeardownBlock { remove(name) }"), "what it makes is removed when the test ends")
        XCTAssertTrue(helper.contains("removePersistentDomain(forName: name)"))
    }

    func testTheRulesSeeEverySpelling() throws {
        let spellings = [
            (Self.opensASuite, "let defaults = UserDefaults(suiteName: name)"),
            (Self.opensASuite, "UserDefaults( suiteName: \"x\")?.set(1, forKey: \"k\")"),
            (Self.standardDefaults, "UserDefaults.standard.set(1, forKey: \"k\")"),
            (Self.standardDefaults, "let plain = UserDefaults()"),
            (Self.standardDefaults, "Store(defaults: UserDefaults .standard)")
        ]
        for (pattern, spelling) in spellings {
            XCTAssertEqual(try Self.places(of: pattern, in: [("Spelling.swift", spelling)]).count, 1, spelling)
        }
        let quiet = """
        // UserDefaults(suiteName: "x") and UserDefaults.standard in a comment open nothing
        let text = "UserDefaults()"
        let defaults = try TestDefaults.fresh(self)
        func make(defaults: UserDefaults) {}
        """
        for pattern in [Self.opensASuite, Self.standardDefaults] {
            XCTAssertEqual(try Self.places(of: pattern, in: [("Quiet.swift", quiet)]), [], "a mention opens nothing")
        }
    }
}
