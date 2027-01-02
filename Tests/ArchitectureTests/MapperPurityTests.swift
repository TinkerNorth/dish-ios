// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Guarantees every mapper under `Sources/Dish/UI/Mappers/` and
/// `Sources/DishTV/Mappers/` stays a pure, synchronous value projection:
/// zero `AppModel`/`AppContainer`/`*Store` references, zero `async`/`Task {`,
/// zero uninjected `Date()` calls, and zero UIKit/Foundation IO.
final class MapperPurityTests: XCTestCase {

    private static let mapperRoots = [
        "Sources/Dish/UI/Mappers",
        "Sources/DishTV/Mappers"
    ]

    private static let bannedStoreTypes = [
        "AppModel",
        "AppContainer",
        "PlaySessionStore",
        "ConnectionsStore",
        "ControllersStore",
        "LibraryStore",
        "SettingsStore",
        "DiagnosticsStore"
    ]

    private static let bannedIoTokens = [
        "UIPasteboard",
        "UIApplication",
        "UserDefaults",
        "URLSession"
    ]

    private var mapperFiles: [String] {
        Self.mapperRoots.flatMap(RepoFiles.swiftFiles)
    }

    func testMappersReferenceNoModelContainerOrStores() throws {
        let pattern = #"\b("# + Self.bannedStoreTypes.joined(separator: "|") + #")\b"#
        let regex = try NSRegularExpression(pattern: pattern)
        var offenders: [String] = []
        for file in mapperFiles {
            let lines = try RepoFiles.offendingLines(in: file) { line in
                Self.isCode(line) && Self.matches(regex, line)
            }
            offenders.append(contentsOf: lines)
        }
        XCTAssertEqual(offenders, [], "mappers must take pure facts, never AppModel, AppContainer, or UI stores")
    }

    func testMappersAreSynchronousAndSpawnNoTasks() throws {
        let regex = try NSRegularExpression(pattern: #"\basync\b|\bTask\s*\{"#)
        var offenders: [String] = []
        for file in mapperFiles {
            let lines = try RepoFiles.offendingLines(in: file) { line in
                Self.isCode(line) && Self.matches(regex, line)
            }
            offenders.append(contentsOf: lines)
        }
        XCTAssertEqual(offenders, [], "mappers must remain synchronous pure functions without Task spawns")
    }

    func testMappersAvoidUninjectedDateCalls() throws {
        let date = try NSRegularExpression(
            pattern: #"\bDate\s*\(\s*\)|\bDate\s*\.\s*(?:now|init)\b|\bDate\s*\(\s*timeIntervalSinceNow|\bCFAbsoluteTimeGetCurrent\b"#
        )
        let defaultParameter = try NSRegularExpression(pattern: #"^(?!.*\b(?:let|var)\b).*\w\s*:\s*Date\s*=\s*Date\(\)"#)
        var offenders: [String] = []
        for file in mapperFiles {
            let lines = try RepoFiles.offendingLines(in: file) { line in
                Self.isCode(line) && Self.matches(date, line) && !Self.matches(defaultParameter, line)
            }
            offenders.append(contentsOf: lines)
        }
        XCTAssertEqual(offenders, [], "inject `now: Date` into mappers instead of reading the clock in the body")
    }

    func testMappersPerformNoPlatformIO() throws {
        var offenders: [String] = []
        for file in mapperFiles {
            let lines = try RepoFiles.offendingLines(in: file) { line in
                Self.isCode(line) && Self.bannedIoTokens.contains { line.contains($0) }
            }
            offenders.append(contentsOf: lines)
        }
        XCTAssertEqual(offenders, [], "mappers must not access UIKit or Foundation IO APIs")
    }

    private static func isCode(_ line: String) -> Bool {
        !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
    }

    private static func matches(_ regex: NSRegularExpression, _ line: String) -> Bool {
        regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }
}
