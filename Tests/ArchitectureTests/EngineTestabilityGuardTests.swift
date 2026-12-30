// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Mechanically guards headless coordinator testability and sub-layer purity:
/// 1. Zero discarded `ScreenSessionReducer` effect arrays (`_ = applySessionEvent` / `reduceScreenSession`).
/// 2. Zero uninjected dates in `Coordinators/`, `UIState/` & `Screen/`.
/// 3. Zero static hardware probes in `Coordinators/`, `UIState/` & `Screen/` outside the adapters:
///    an owner asks the port the root's seams handed it.
/// 4. Zero raw `Task.sleep` in `Coordinators/`, `UIState/` & `Screen/` (use `Ticker`).
/// 5. Strict sub-layer import boundaries for `Coordinators/` & `UIState/`.
/// 6. The `UIState/` stores forward: no `default:` arm and no `Task` of their own.
/// 7. A coordinator builds its projector once, not on every fact read.
/// 8. Neither the root nor a coordinator is `@Observable`, the overlay controller excepted (`ERR-R4-17`).
final class EngineTestabilityGuardTests: XCTestCase {

    /// Zero discarded reducer effects (`Wave 2` invariant locked).
    private static let discardedEffectRatchet: Set<String> = []

    private static let pureEngineSubdirs = [
        "Sources/DishEngine/Coordinators",
        "Sources/DishEngine/UIState"
    ]

    private static let controlPlaneDirs = pureEngineSubdirs + ["Sources/DishEngine/Screen"]

    /// The files in those folders that are the hardware's side of a port: the
    /// probes, the ports' system answers, and the media and sound paths that
    /// describe this device to a PC.
    private static let hardwareAdapters: Set = [
        "Sources/DishEngine/Screen/ScreenAudioPlayer+Output.swift",
        "Sources/DishEngine/Screen/ScreenCollaboratorPorts.swift",
        "Sources/DishEngine/Screen/ScreenHardwareCaps.swift",
        "Sources/DishEngine/Screen/ScreenMediaClient.swift"
    ]

    private static let systemAnswersHome = "Sources/DishEngine/AppContainerSeams.swift"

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

    func testTheControlPlaneAvoidsUninjectedDatesAndRawTaskSleep() throws {
        let date = try NSRegularExpression(
            pattern: #"\bDate\s*\(\s*\)|\bDate\s*\.\s*(?:now|init)\b|\bDate\s*\(\s*timeIntervalSinceNow|\bCFAbsoluteTimeGetCurrent\b"#
        )
        let defaultParameter = try NSRegularExpression(pattern: #"^(?!.*\b(?:let|var)\b).*\w\s*:[^=]*=\s*Date\s*(?:\(\s*\)|\.\s*init\b)"#)
        var dateOffenders: [String] = []
        var sleepOffenders: [String] = []
        for dir in Self.controlPlaneDirs {
            for file in RepoFiles.swiftFiles(under: dir) {
                let badDates = try RepoFiles.offendingLines(in: file) { line in
                    Self.isCode(line) && Self.matches(date, line) && !Self.matches(defaultParameter, line)
                }
                dateOffenders.append(contentsOf: badDates)
                let badSleeps = try RepoFiles.offendingLines(in: file) { line in
                    Self.isCode(line) && line.contains("Task.sleep")
                }
                sleepOffenders.append(contentsOf: badSleeps)
            }
        }
        XCTAssertEqual(dateOffenders, [], "inject ClockPort or a now closure into Coordinators/, UIState/ and Screen/")
        XCTAssertEqual(sleepOffenders, [], "inject Ticker instead of calling Task.sleep in Coordinators/, UIState/ and Screen/")
    }

    func testOnlyTheAdaptersProbeTheHardware() throws {
        let probe = try NSRegularExpression(
            pattern: #"\bScreenHardwareCaps\s*\.|\bVTIsHardwareDecodeSupported\b|\bAVAudioSession\s*\.\s*sharedInstance\b"#
        )
        let probing = try Set(Self.controlPlaneDirs.flatMap(RepoFiles.swiftFiles(under:)).filter { file in
            try !RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(probe, $0) }.isEmpty
        })
        XCTAssertEqual(
            probing.subtracting(Self.hardwareAdapters).sorted(),
            [],
            "a coordinator asks AudioOutputInfoProviding or HardwareCapabilitiesProviding, which a test can answer for"
        )
        XCTAssertEqual(Self.hardwareAdapters.subtracting(probing).sorted(), [], "remove a file that no longer probes from the adapters")
    }

    func testOnlyTheSeamsMakeTheSystemsHardwareAnswers() throws {
        let systemAnswer = try NSRegularExpression(
            pattern: #"\b(?:System(?:HardwareCapabilities|AudioOutputInfo)Provider|LiveWakePacketSender)\s*\("#
        )
        var makers: [String] = []
        for file in RepoFiles.swiftFiles(under: "Sources") {
            makers += try RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(systemAnswer, $0) }
        }
        XCTAssertEqual(makers.count, 3, "the scan must read the three the seams default to")
        XCTAssertEqual(
            makers.filter { !$0.hasPrefix(Self.systemAnswersHome + ":") },
            [],
            "an owner is handed its port: a default of its own lets a caller forget it and reach the real device or network"
        )
    }

    func testACoordinatorResolvesTheCapabilityGateThroughItsPort() throws {
        var offenders: [String] = []
        for dir in Self.controlPlaneDirs {
            for file in RepoFiles.swiftFiles(under: dir) {
                offenders += try Self.gateCalls(in: RepoFiles.read(file))
                    .filter { !$0.arguments.contains("device:") }
                    .map { "\(file):\($0.line)" }
            }
        }
        XCTAssertEqual(offenders, [], "StreamCapabilityGate.resolve probes the device itself unless it is handed `device:`")
        let sample = "let gate = StreamCapabilityGate.resolve(\n    display: metrics,\n    hostScreen: host(for: id)\n)\n"
        XCTAssertEqual(Self.gateCalls(in: sample).map(\.line), [1], "the rule must see a call that spans lines")
        XCTAssertFalse(Self.gateCalls(in: sample).contains { $0.arguments.contains("device:") })
    }

    /// Every `StreamCapabilityGate.resolve(...)` call in `source`: its line and
    /// the text between its parentheses.
    private static func gateCalls(in source: String) -> [(line: Int, arguments: String)] {
        let opener = "StreamCapabilityGate.resolve("
        var calls: [(line: Int, arguments: String)] = []
        var searchFrom = source.startIndex
        while let found = source.range(of: opener, range: searchFrom ..< source.endIndex) {
            var depth = 1
            var cursor = found.upperBound
            while cursor < source.endIndex, depth > 0 {
                if source[cursor] == "(" {
                    depth += 1
                } else if source[cursor] == ")" {
                    depth -= 1
                }
                cursor = source.index(after: cursor)
            }
            let line = source[..<found.lowerBound].reduce(into: 1) { count, character in
                if character == "\n" {
                    count += 1
                }
            }
            calls.append((line, String(source[found.upperBound ..< cursor])))
            searchFrom = cursor
        }
        return calls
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
