// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// What the Apple TV views draw is decided in `Sources/DishTV/Mappers`, and
/// every decision made there is tested: each mapper file has its suite under
/// `Tests/DishTVTests/Mappers`, and each function another file can call is
/// named by at least one test.
final class TVMapperCoverageTests: XCTestCase {

    private static let mappers = "Sources/DishTV/Mappers"
    private static let suites = "Tests/DishTVTests/Mappers"

    func testEveryMapperFileHasItsSuite() {
        let files = RepoFiles.swiftFiles(under: Self.mappers).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        XCTAssertGreaterThan(files.count, 5, "the sweep must find the mapper files")
        let suites = Set(RepoFiles.swiftFiles(under: Self.suites).map { URL(fileURLWithPath: $0).lastPathComponent })
        let missing = files.filter { $0.hasSuffix("Mappers") && !suites.contains("\($0)Tests.swift") }
        XCTAssertEqual(missing, [], "a mapper file X.swift is tested in \(Self.suites)/XTests.swift")
    }

    /// The top-level functions of `source` that another file can call:
    /// every one that is not `private` or `fileprivate`, whatever else it
    /// says before `func`.
    private static func callableFunctions(in source: String) throws -> [String] {
        let declaration = try NSRegularExpression(
            pattern: #"^(?!(?:[\w@()]+ )*(?:private|fileprivate) )(?:[\w@()]+ )*func (\w+)"#,
            options: .anchorsMatchLines
        )
        return ViewSweep.captures(declaration, group: 1, in: source)
    }

    func testEveryMapperFunctionAnotherFileCanCallIsNamedByATest() throws {
        let declared = try Set(RepoFiles.swiftFiles(under: Self.mappers).flatMap { try Self.callableFunctions(in: RepoFiles.read($0)) })
        XCTAssertGreaterThan(declared.count, 60, "the sweep must find the mapper functions")
        let tests = try RepoFiles.swiftFiles(under: "Tests/DishTVTests").map(RepoFiles.read).joined(separator: "\n")
        let unnamed = try declared.sorted().filter { name in
            try !ViewSweep.matches(NSRegularExpression(pattern: #"\b"# + name + #"\b"#), tests)
        }
        XCTAssertEqual(unnamed, [], "every function under \(Self.mappers) that is not private is named by a test under Tests/DishTVTests")
    }

    func testAFunctionIsCountedWhateverItsAccessUnlessItIsPrivate() throws {
        let source = """
        package func packaged() {}
        func plain() {}
        public func open() {}
        @MainActor package func isolated() {}
        private func hidden() {}
        fileprivate func fileOnly() {}
        @MainActor private func hiddenToo() {}
        struct Holder {
            func member() {}
        }
        """
        XCTAssertEqual(try Self.callableFunctions(in: source), ["packaged", "plain", "open", "isolated"])
    }
}
