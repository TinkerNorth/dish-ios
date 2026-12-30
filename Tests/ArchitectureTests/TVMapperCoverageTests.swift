// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// What the Apple TV views draw is decided in `Sources/DishTV/Mappers`, and
/// every decision made there is tested: each mapper file has its suite under
/// `Tests/DishTVTests/Mappers`, and each `package func` a view can call is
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

    func testEveryPackageMapperFunctionIsNamedByATest() throws {
        let declaration = try NSRegularExpression(pattern: #"^package func (\w+)"#, options: .anchorsMatchLines)
        let declared = try Set(RepoFiles.swiftFiles(under: Self.mappers).flatMap { file in
            try ViewSweep.captures(declaration, group: 1, in: RepoFiles.read(file))
        })
        XCTAssertGreaterThan(declared.count, 60, "the sweep must find the mapper functions")
        let tests = try RepoFiles.swiftFiles(under: "Tests/DishTVTests").map(RepoFiles.read).joined(separator: "\n")
        let unnamed = try declared.sorted().filter { name in
            try !ViewSweep.matches(NSRegularExpression(pattern: #"\b"# + name + #"\b"#), tests)
        }
        XCTAssertEqual(unnamed, [], "every package func under \(Self.mappers) is named by a test under Tests/DishTVTests")
    }
}
