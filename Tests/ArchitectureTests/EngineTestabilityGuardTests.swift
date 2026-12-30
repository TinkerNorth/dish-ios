// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Mechanically guards headless coordinator testability and sub-layer purity:
/// 1. Zero discarded `ScreenSessionReducer` effect arrays (`_ = applySessionEvent` / `reduceScreenSession`).
/// 2. Zero uninjected `Date()` calls in `Coordinators/` & `UIState/`.
/// 3. Zero raw `Task.sleep` in `Coordinators/` & `UIState/` (use `Ticker`).
/// 4. Strict sub-layer import boundaries for `Coordinators/` & `UIState/`.
/// 5. The `UIState/` stores forward: no `default:` arm and no `Task` of their own.
/// 6. A coordinator builds its projector once, not on every fact read.
/// 7. Neither the root nor a coordinator is `@Observable`, the overlay controller excepted (`ERR-R4-17`).
final class EngineTestabilityGuardTests: XCTestCase {

    /// Zero discarded reducer effects (`Wave 2` invariant locked).
    private static let discardedEffectRatchet: Set<String> = []

    private static let pureEngineSubdirs = [
        "Sources/DishEngine/Coordinators",
        "Sources/DishEngine/UIState"
    ]

    private static let pureEngineAllowedImports: Set = [
        "Foundation",
        "Observation",
        "DishCore",
        "DishKernel"
    ]

    func testNoDiscardedScreenSessionReducerEffects() throws {
        let regex = try NSRegularExpression(pattern: #"_\s*=\s*(applySessionEvent|reduceScreenSession|reduce\w+Session)\("#)
        var offendingFiles: Set<String> = []
        var unexpected: [String] = []
        for file in RepoFiles.swiftFiles(under: "Sources") {
            let lines = try RepoFiles.offendingLines(in: file) { line in
                Self.isCode(line) && Self.matches(regex, line)
            }
            if !lines.isEmpty {
                offendingFiles.insert(file)
                if !Self.discardedEffectRatchet.contains(file) {
                    unexpected.append(contentsOf: lines)
                }
            }
        }
        XCTAssertEqual(unexpected, [], "never discard ScreenSessionReducer [ScreenSessionEffect] results")
        let stale = Self.discardedEffectRatchet.subtracting(offendingFiles).sorted()
        XCTAssertEqual(stale, [], "remove cleaned files from discardedEffectRatchet")
    }

    func testCoordinatorsAndUIStateAvoidUninjectedDateAndRawTaskSleep() throws {
        let defaultDate = try NSRegularExpression(pattern: #"=\s*Date(\(\)|\.init)"#)
        var dateOffenders: [String] = []
        var sleepOffenders: [String] = []
        for dir in Self.pureEngineSubdirs {
            for file in RepoFiles.swiftFiles(under: dir) {
                let badDates = try RepoFiles.offendingLines(in: file) { line in
                    Self.isCode(line) && line.contains("Date()") && !Self.matches(defaultDate, line)
                }
                dateOffenders.append(contentsOf: badDates)
                let badSleeps = try RepoFiles.offendingLines(in: file) { line in
                    Self.isCode(line) && line.contains("Task.sleep")
                }
                sleepOffenders.append(contentsOf: badSleeps)
            }
        }
        XCTAssertEqual(dateOffenders, [], "inject ClockPort or now closure into Coordinators/ and UIState/")
        XCTAssertEqual(sleepOffenders, [], "inject Ticker instead of calling Task.sleep directly in Coordinators/ and UIState/")
    }

    func testCoordinatorsAndUIStateRespectPureImportBoundaries() throws {
        var offenders: [String] = []
        for dir in Self.pureEngineSubdirs {
            for file in RepoFiles.swiftFiles(under: dir) {
                let imports = try RepoFiles.imports(of: RepoFiles.read(file))
                let forbidden = imports.filter { !Self.pureEngineAllowedImports.contains($0) }
                if !forbidden.isEmpty {
                    offenders.append("\(file) imports \(forbidden)")
                }
            }
        }
        XCTAssertEqual(offenders, [], "Coordinators/ and UIState/ may import only Foundation, Observation, DishCore, DishKernel")
    }

    func testUIStoresForwardWithoutDefaultArmsOrTasksOfTheirOwn() throws {
        let task = try NSRegularExpression(pattern: #"\bTask(\.detached)?\s*[({]"#)
        var defaultArms: [String] = []
        var tasks: [String] = []
        for file in RepoFiles.swiftFiles(under: "Sources/DishEngine/UIState") {
            defaultArms += try RepoFiles.offendingLines(in: file) { line in
                Self.isCode(line) && line.contains("default:")
            }
            tasks += try RepoFiles.offendingLines(in: file) { line in
                Self.isCode(line) && Self.matches(task, line)
            }
        }
        XCTAssertEqual(defaultArms, [], "a store's intent switch names every case, so a new intent cannot compile and do nothing")
        XCTAssertEqual(tasks, [], "a store forwards; what an intent starts belongs in its coordinator")
    }

    func testACoordinatorBuildsItsProjectorOnce() throws {
        let rebuilt = try NSRegularExpression(pattern: #"\bvar\s+\w+\s*:\s*\w+Projector\s*\{"#)
        var offenders: [String] = []
        for file in RepoFiles.swiftFiles(under: "Sources/DishEngine/Coordinators") {
            offenders += try RepoFiles.offendingLines(in: file) { line in
                Self.isCode(line) && Self.matches(rebuilt, line)
            }
        }
        XCTAssertEqual(offenders, [], "a computed property that makes a projector rebuilds it on every read; hold it lazily")
    }

    func testOnlyTheOverlayControllerIsObservableAmongTheRootAndItsCoordinators() throws {
        let observable = try NSRegularExpression(pattern: #"@Observable\b"#)
        let files = RepoFiles.swiftFiles(under: "Sources/DishEngine/Coordinators")
            + RepoFiles.swiftFiles(under: "Sources/DishEngine").filter { $0.hasPrefix("Sources/DishEngine/AppContainer") }
        XCTAssertTrue(files.contains("Sources/DishEngine/AppContainer.swift"), "the scan must read the root")
        let marked = try files.filter { file in
            try !RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(observable, $0) }.isEmpty
        }
        XCTAssertEqual(
            marked,
            ["Sources/DishEngine/Coordinators/PlayOverlayController.swift"],
            "the root and a coordinator publish through StateSource; only the overlay controller, a leaf the stores project, is observed"
        )
    }

    private static func isCode(_ line: String) -> Bool {
        !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
    }

    private static func matches(_ regex: NSRegularExpression, _ line: String) -> Bool {
        regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }
}
