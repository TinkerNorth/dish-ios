// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Enumeration rules for Layer-3 coordinators and Layer-4 UI stores:
/// 1. Every unit with behavior under `Sources/DishEngine/Coordinators/` and
///    `Sources/DishEngine/UIState/` has at least one mirrored `<Stem>*Tests.swift`
///    under `Tests/DishEngineTests/<Layer>/`.
/// 2. Every test file under `Tests/DishEngineTests/{Coordinators,UIState}/`
///    matches a source unit stem (no unowned stray test files).
/// 3. Every non-private entry point of those units is named by a test in its
///    own mirrored suite(s), unless explicitly justified in the shrink-only
///    `exemptEntryPoints` map (currently empty).
final class EngineCoverageTests: XCTestCase {

    private static let layers = ["Coordinators", "UIState"]

    /// Shrink-only map `"<Layer>/<Stem>.<member>" : "<reason>"`. Entries must
    /// be removed as soon as a mirrored suite covers the member.
    private static let exemptEntryPoints: [String: String] = [:]

    /// Pure parameter/dependency bags whose stored fields are constructor inputs
    /// rather than coordinator entry points.
    private static let excludedTypeNames: Set = [
        "Hooks",
        "Dependencies",
        "AppLifecycleDependencies",
        "DiagnosticsEnvironment",
        "RuntimeState"
    ]

    func testEveryCoordinatorAndUIStoreHasAMirroredSuiteAndEveryEntryPointIsNamed() throws {
        var totalUnits = 0
        var totalEntryPoints = 0
        var missingSuites: [String] = []
        var strayTests: [String] = []
        var missingEntries: [String] = []
        var coveredKeys: Set<String> = []

        for layer in Self.layers {
            let sources = try Self.files(under: "Sources/DishEngine/\(layer)")
            let tests = try Self.files(under: "Tests/DishEngineTests/\(layer)")
            let report = try Self.auditLayer(layer, sources: sources, tests: tests)
            totalUnits += report.units
            totalEntryPoints += report.entryPoints
            missingSuites.append(contentsOf: report.missingSuites)
            strayTests.append(contentsOf: report.strayTests)
            missingEntries.append(contentsOf: report.missingEntries)
            coveredKeys.formUnion(report.coveredKeys)
        }

        XCTAssertGreaterThanOrEqual(totalUnits, 35, "the scan must see every coordinator and UI store")
        XCTAssertGreaterThanOrEqual(totalEntryPoints, 600, "the scan must see the layer entry points")
        XCTAssertEqual(missingSuites, [], "add a mirrored <Stem>Tests.swift suite for every coordinator and UI store")
        XCTAssertEqual(strayTests, [], "every test file under Coordinators/ or UIState/ must belong to a unit")

        let unexemptMissing = missingEntries.filter { Self.exemptEntryPoints[$0] == nil }
        XCTAssertEqual(unexemptMissing, [], "name every non-private entry point in its unit's own mirrored suite(s)")

        let staleExemptions = Self.exemptEntryPoints.keys.filter { coveredKeys.contains($0) }.sorted()
        XCTAssertEqual(staleExemptions, [], "remove covered entry points from exemptEntryPoints")
    }

    func testMissingSuiteStraySuiteAndUncoveredEntryPointAreCaught() throws {
        let sources = [
            "Sources/DishEngine/Coordinators/AlphaCoordinator.swift": """
            final class AlphaCoordinator {
                func covered() {}
                func forgotten() {}
                func helperForTesting() {}
                private func internalHelper() {}
                var onHook: (@MainActor () -> Void)?
            }
            """,
            "Sources/DishEngine/Coordinators/BetaCoordinator.swift": """
            final class BetaCoordinator {
                func lonely() {}
            }
            """
        ]
        let tests = [
            "Tests/DishEngineTests/Coordinators/AlphaCoordinatorTests.swift": """
            final class AlphaCoordinatorTests: XCTestCase {
                func testAlpha() {
                    alpha.covered()
                }
            }
            """,
            "Tests/DishEngineTests/Coordinators/OrphanTests.swift": """
            final class OrphanTests: XCTestCase {}
            """
        ]

        let report = try Self.auditLayer("Coordinators", sources: sources, tests: tests)
        XCTAssertEqual(report.missingSuites, ["Coordinators/BetaCoordinator"])
        XCTAssertEqual(report.strayTests, ["Coordinators/OrphanTests.swift"])
        XCTAssertEqual(
            report.missingEntries,
            ["Coordinators/AlphaCoordinator.forgotten", "Coordinators/BetaCoordinator.lonely"]
        )
        XCTAssertTrue(report.coveredKeys.contains("Coordinators/AlphaCoordinator.covered"))
        XCTAssertFalse(report.coveredKeys.contains("Coordinators/AlphaCoordinator.helperForTesting"))
        XCTAssertFalse(report.coveredKeys.contains("Coordinators/AlphaCoordinator.onHook"))
    }

    private struct LayerReport {
        var units = 0
        var entryPoints = 0
        var missingSuites: [String] = []
        var strayTests: [String] = []
        var missingEntries: [String] = []
        var coveredKeys: Set<String> = []
    }

    private struct Patterns {
        let typeDecl: NSRegularExpression
        let funcDecl: NSRegularExpression
        let varDecl: NSRegularExpression
        let hookClosure: NSRegularExpression

        init() throws {
            typeDecl = try NSRegularExpression(
                pattern: #"^\s*(?:[\w@()]+\s+)*(class|struct|actor|enum|extension)\s+([A-Za-z_]\w*)"#
            )
            funcDecl = try NSRegularExpression(
                pattern: #"^\s*(?:[\w@()]+\s+)*func\s+([A-Za-z_]\w*)\s*(?:<[^>]*>)?\s*\("#
            )
            varDecl = try NSRegularExpression(
                pattern: #"^\s*(?:[\w@()]+\s+)*(?:var|let)\s+([A-Za-z_]\w*)\b"#
            )
            hookClosure = try NSRegularExpression(pattern: #":\s*\(.*->.*\)\?"#)
        }
    }

    private static func files(under dir: String) throws -> [String: String] {
        try Dictionary(uniqueKeysWithValues: RepoFiles.swiftFiles(under: dir).map { try ($0, RepoFiles.read($0)) })
    }

    private static func auditLayer(
        _ layer: String,
        sources: [String: String],
        tests: [String: String]
    ) throws -> LayerReport {
        let patterns = try Patterns()
        let strippedTests: [(name: String, code: String)] = tests
            .sorted { $0.key < $1.key }
            .map { (URL(fileURLWithPath: $0.key).lastPathComponent, SwiftLexStripper.strip($0.value)) }
        let stems = sources.keys.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }.sorted()

        var report = LayerReport()
        for (testName, _) in strippedTests where !stems.contains(where: { testName.hasPrefix($0) }) {
            report.strayTests.append("\(layer)/\(testName)")
        }

        for (path, raw) in sources.sorted(by: { $0.key < $1.key }) {
            let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            let entries = entryPoints(in: SwiftLexStripper.strip(raw), patterns: patterns)
            guard !entries.isEmpty else { continue }
            report.units += 1
            report.entryPoints += entries.count

            let matching = strippedTests.filter { $0.name.hasPrefix(stem) && $0.name.hasSuffix("Tests.swift") }
            if matching.isEmpty {
                report.missingSuites.append("\(layer)/\(stem)")
            }
            let combined = matching.map(\.code).joined(separator: "\n")
            for entry in entries {
                let key = "\(layer)/\(stem).\(entry)"
                if hasWord(entry, in: combined) {
                    report.coveredKeys.insert(key)
                } else {
                    report.missingEntries.append(key)
                }
            }
        }
        return report
    }

    private static func entryPoints(in stripped: String, patterns: Patterns) -> [String] {
        var members: Set<String> = []
        var depth = 0
        var inPublicType = false
        var hooksDepth: Int?

        for line in stripped.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if depth == 0 {
                inPublicType = handleTopLevel(line, patterns: patterns, into: &members)
            }
            if line.contains("struct Hooks") {
                hooksDepth = depth + 1
            }
            if depth == 1, inPublicType, hooksDepth == nil {
                collectMember(line, patterns: patterns, into: &members)
            }
            depth += line.count { $0 == "{" } - line.count { $0 == "}" }
            if let target = hooksDepth, depth < target {
                hooksDepth = nil
            }
            if depth == 0 {
                inPublicType = false
            }
        }
        return members.sorted()
    }

    private static func handleTopLevel(_ line: String, patterns: Patterns, into members: inout Set<String>) -> Bool {
        let isPrivate = isPrivateLine(line)
        if let pair = twoCaptures(patterns.typeDecl, in: line) {
            return !isPrivate && pair.0 != "enum" && !excludedTypeNames.contains(pair.1)
        }
        if !isPrivate, let fn = firstCapture(patterns.funcDecl, in: line), !fn.hasSuffix("ForTesting") {
            members.insert(fn)
        }
        return false
    }

    private static func collectMember(_ line: String, patterns: Patterns, into members: inout Set<String>) {
        guard !isPrivateLine(line) else { return }
        if let fn = firstCapture(patterns.funcDecl, in: line) {
            if !fn.hasSuffix("ForTesting"), fn != "wire" {
                members.insert(fn)
            }
            return
        }
        if let name = firstCapture(patterns.varDecl, in: line),
           !name.hasSuffix("ForTesting"),
           patterns.hookClosure.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) == nil
        {
            members.insert(name)
        }
    }

    private static func isPrivateLine(_ line: String) -> Bool {
        line.range(of: #"\b(?:private|fileprivate)\b"#, options: .regularExpression) != nil
    }

    private static func hasWord(_ word: String, in text: String) -> Bool {
        text.range(of: #"\b\#(NSRegularExpression.escapedPattern(for: word))\b"#, options: .regularExpression) != nil
    }

    private static func firstCapture(_ regex: NSRegularExpression, in text: String) -> String? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func twoCaptures(_ regex: NSRegularExpression, in text: String) -> (String, String)? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r1 = Range(match.range(at: 1), in: text),
              let r2 = Range(match.range(at: 2), in: text) else { return nil }
        return (String(text[r1]), String(text[r2]))
    }
}
