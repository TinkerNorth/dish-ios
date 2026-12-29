// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// A view is layout (CONTRIBUTING, "Touching the UI"): every file under
/// `Sources/Dish` that declares a `View` draws a mapper's state and calls
/// intents. It reads no clock, does no IO, formats no words, subscribes to
/// nothing, observes no engine object and makes no domain decision.
///
/// The rules, each with what catches it and where it applies:
///
/// - V1 no clock: `Date()`, `TimelineView`. Every view.
/// - V2 no IO: `UIPasteboard`, `UIApplication`, `UserDefaults`, `URLSession`,
///   `Bundle.main`, `UIDevice`. Every view.
/// - V3 no waiting: `Task.sleep`, `Timer.`, `DispatchQueue.`. Every view.
/// - V4 no subscriptions: `.sink(`, `withObservationTracking`. Every view.
/// - V5 no formatting: `String(format:`, `.formatted(`, any `…Formatter`.
///   Every view.
/// - V6 two objects observed: an `@Environment(Type.self)` of any type but
///   `AppModel` and `NavigationStore`; `@Bindable`, `@ObservedObject`,
///   `@StateObject` and `@EnvironmentObject` nowhere under `Sources/Dish`.
/// - V7 no engine objects: `localNetwork.`, `preferences.`, `onboarding.`,
///   `appearance.`, `device.`, `streaming.`, `setupSource.`, `stores.`, `screen.`.
///   Every view.
/// - V8 the model is facts and intents: `model.<name>` where `<name>` is
///   neither a fact (a `var` of an `AppModel` file) nor an intent (a `func`
///   of one). Every view.
/// - V9 no decision on the model: `if`, `guard` or `switch` over a fact (an
///   intent's answer is the model's decision), a ternary on `model.…`, a
///   lookup (`.first`, `.filter`, `.contains`, `.isEmpty`, `.count`, `.map`)
///   on a fact. Every view.
/// - V10 no token picked: a ternary between `DishTheme` or `DishFont`
///   tokens or `Color.clear`. Pages.
/// - V11 no boolean rules: `&&`, `||`. Pages.
/// - V12 no fallback words: `??`, `.isEmpty ?`. Pages.
/// - V13 no window traits: `@Environment(\.horizontalSizeClass)`,
///   `@Environment(\.verticalSizeClass)`, `userInterfaceIdiom`. Every file
///   under `Sources/Dish` but the scene and its seams, which read them once
///   and hand them down as `windowFacts` and the device's idiom.
/// - V14 a page reads its slice: `model.shellFacts`, the whole, anywhere but
///   `DiagnosticsPage.swift`, the one page that reads across the slices.
///
/// "Pages" are every view but the components, which own their states: the
/// kit and the theme.
final class ViewPurityTests: XCTestCase {

    private enum Scope {
        case everyView
        case pages
    }

    private struct Rule {
        let name: String
        let pattern: String
        let scope: Scope
    }

    private static let engineObjects = [
        "localNetwork", "preferences", "onboarding", "appearance", "device", "streaming", "setupSource", "stores", "screen"
    ]
    private static let observable: Set = ["AppModel", "NavigationStore"]
    private static let tvObservable: Set = ["AppModel", "NavigationStore", "TVShellState"]
    private static let tvNotViews = [
        "Sources/DishTV/TVSceneRoot.swift",
        "Sources/DishTV/Play/TVPlayInputHost.swift",
        "Sources/DishTV/Play/TVDisplayModeController.swift"
    ]
    private static let tvEveryViewRules = [
        "V1 no clock", "V2 no IO", "V3 no waiting", "V4 no subscriptions", "V5 no formatting", "V7 no engine objects"
    ]
    private static let lookups = "first|filter|contains|isEmpty|count|map"
    private static let observationWrappers = ["@Bindable", "@ObservedObject", "@StateObject", "@EnvironmentObject"]

    private static let rules = [
        Rule(name: "V1 no clock", pattern: #"Date\(\)|TimelineView"#, scope: .everyView),
        Rule(
            name: "V2 no IO",
            pattern: #"UIPasteboard|UIApplication|\bUserDefaults\b|URLSession|Bundle\.main|UIDevice"#
                + #"|ProcessInfo\.processInfo|\bUIScreen\.main\b"#,
            scope: .everyView
        ),
        Rule(name: "V3 no waiting", pattern: #"Task\.sleep|\bTimer\.|DispatchQueue\."#, scope: .everyView),
        Rule(name: "V4 no subscriptions", pattern: #"\.sink\(|withObservationTracking"#, scope: .everyView),
        Rule(name: "V5 no formatting", pattern: #"String\(format:|\.formatted\(|\b\w*Formatter\b"#, scope: .everyView),
        Rule(name: "V7 no engine objects", pattern: #"(?<![\w.$])("# + engineObjects.joined(separator: "|") + #")\."#, scope: .everyView),
        Rule(
            name: "V9 no decision on the model",
            pattern: #"\b(if|guard|switch)\b.*\bmodel\.\w+\b(?!\()|\bmodel\.[\w.]+\s+\?\s|\bmodel\.\w+(\.\w+)*\.("# + lookups + #")\b"#,
            scope: .everyView
        ),
        Rule(name: "V10 no token picked", pattern: #"\?\s*(DishTheme\.\w+|DishFont\.\w+|Color\.clear)\s*:"#, scope: .pages),
        Rule(name: "V11 no boolean rules", pattern: #"&&|\|\|"#, scope: .pages),
        Rule(name: "V12 no fallback words", pattern: #"\?\?|\.isEmpty\s*\?"#, scope: .pages)
    ]

    /// The scene and its seams are not views: they are where the host's
    /// singletons and the window's traits are allowed to be read.
    private static let notViews = [
        "Sources/Dish/DishScene.swift", "Sources/Dish/Scene/", "Sources/Dish/UI/Shell/ShellEnvironment.swift"
    ]

    /// V13: what the window is (its size classes, the device) is read by the
    /// scene alone; a page lays out from the facts it hands down.
    private static let windowTraits = #"@Environment\(\s*\\\.(horizontalSizeClass|verticalSizeClass)\b|userInterfaceIdiom"#

    /// Components own their states and may pick a token by their own flag.
    private static let components = ["Sources/Dish/UI/Kit/", "Sources/Dish/UI/Theme.swift"]

    private static func declaresAView(_ source: String) -> Bool {
        source.range(of: #"(struct|extension)\s+\w+(<[^>]*>)?\s*:\s*([\w, ]*,\s*)?View\b"#, options: .regularExpression) != nil
    }

    private static func knownViewNames(under directory: String) throws -> Set<String> {
        let regex = try NSRegularExpression(pattern: #"\bstruct\s+(\w+)(?:<[^>]*>)?\s*:\s*([\w, ]*,\s*)?View\b"#)
        var names: Set<String> = []
        for file in RepoFiles.swiftFiles(under: directory) {
            let source = try RepoFiles.read(file)
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                if let range = Range(match.range(at: 1), in: source) {
                    names.insert(String(source[range]))
                }
            }
        }
        return names
    }

    private static func extendsKnownView(_ source: String, knownViews: Set<String>) throws -> Bool {
        let regex = try NSRegularExpression(pattern: #"\bextension\s+(\w+)\b"#)
        for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            if let range = Range(match.range(at: 1), in: source), knownViews.contains(String(source[range])) {
                return true
            }
        }
        return false
    }

    private static func isNotAView(_ file: String) -> Bool {
        notViews.contains { file.hasPrefix($0) }
    }

    private var viewFiles: [String] {
        get throws {
            let known = try Self.knownViewNames(under: "Sources/Dish")
            return try RepoFiles.swiftFiles(under: "Sources/Dish").filter { file in
                let source = try RepoFiles.read(file)
                if Self.declaresAView(source) {
                    return true
                }
                guard !Self.isNotAView(file), !file.hasPrefix("Sources/Dish/UI/Mappers/") else {
                    return false
                }
                return try Self.extendsKnownView(source, knownViews: known)
            }
        }
    }

    /// The code of a line: a whole-line comment is not code.
    private static func isCode(_ line: String) -> Bool {
        !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
    }

    private static func matches(_ regex: NSRegularExpression, _ line: String) -> Bool {
        regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    private static func applies(_ rule: Rule, to file: String) -> Bool {
        let isComponent = components.contains { file.hasPrefix($0) }
        switch rule.scope {
        case .everyView: return true
        case .pages: return !isComponent
        }
    }

    private func offenders(of rule: Rule, in files: [String]) throws -> [String] {
        let regex = try NSRegularExpression(pattern: rule.pattern)
        return try files.filter { Self.applies(rule, to: $0) }.flatMap { file in
            try RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(regex, $0) }
        }
    }

    // MARK: - The rules

    private var tvViewFiles: [String] {
        get throws {
            let known = try Self.knownViewNames(under: "Sources/DishTV")
            return try RepoFiles.swiftFiles(under: "Sources/DishTV")
                .filter { file in !Self.tvNotViews.contains { file.hasPrefix($0) } }
                .filter { file in
                    let source = try RepoFiles.read(file)
                    if Self.declaresAView(source) {
                        return true
                    }
                    guard !file.hasPrefix("Sources/DishTV/Mappers/") else { return false }
                    return try Self.extendsKnownView(source, knownViews: known)
                }
        }
    }

    func testDishTvViewsBreakNoPurityRule() throws {
        let files = try tvViewFiles
        XCTAssertGreaterThan(files.count, 5, "the tvOS purity sweep must cover DishTV views")
        for rule in Self.rules where Self.tvEveryViewRules.contains(rule.name) {
            XCTAssertEqual(try offenders(of: rule, in: files), [], "tvOS \(rule.name)")
        }
        let envRegex = try NSRegularExpression(pattern: #"@Environment\(\s*(\w+)\.self\s*\)"#)
        let wholeFacts = try NSRegularExpression(pattern: #"\bmodel\.shellFacts\b"#)
        for file in files {
            let source = try RepoFiles.read(file)
            let observed = envRegex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
                Range(match.range(at: 1), in: source).map { String(source[$0]) }
            }
            XCTAssertEqual(observed.filter { !Self.tvObservable.contains($0) }, [], "tvOS V6: \(file)")
            let legacyOffenders = try RepoFiles.offendingLines(in: file) { line in
                Self.isCode(line) && Self.observationWrappers.contains { line.contains($0) }
            }
            XCTAssertEqual(legacyOffenders, [], "tvOS V6 legacy wrapper: \(file)")
            let wholeOffenders = try RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(wholeFacts, $0) }
            XCTAssertEqual(wholeOffenders, [], "tvOS V14: \(file)")
        }
    }

    func testTheSweepSeesThePagesAndNotTheScene() throws {
        let files = try viewFiles
        XCTAssertGreaterThan(files.count, 5, "the sweep must see the shell, the pages and the kit")
        XCTAssertTrue(files.contains("Sources/Dish/UI/Shell/ShellView.swift"))
        XCTAssertEqual(files.filter(Self.isNotAView), [], "the scene and its seams declare no view")
    }

    func testAViewBreaksNoPurityRule() throws {
        let files = try viewFiles
        for rule in Self.rules {
            XCTAssertEqual(try offenders(of: rule, in: files), [], "\(rule.name): see CONTRIBUTING, Touching the UI")
        }
    }

    func testOnlyTheSceneReadsTheWindowsTraits() throws {
        let regex = try NSRegularExpression(pattern: Self.windowTraits)
        let files = RepoFiles.swiftFiles(under: "Sources/Dish").filter { !Self.isNotAView($0) }
        XCTAssertGreaterThan(files.count, 20, "the sweep must see the whole UI library")
        for file in files {
            let offenders = try RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(regex, $0) }
            XCTAssertEqual(offenders, [], "V13: \(file) reads the window's traits; take `windowFacts` from the environment")
        }
    }

    /// V14: a page reads the slice it maps and re-renders for that alone;
    /// the whole is Diagnostics', which reads across the slices.
    func testOnlyDiagnosticsReadsTheWholeFacts() throws {
        let regex = try NSRegularExpression(pattern: #"\bmodel\.shellFacts\b"#)
        let files = try viewFiles.filter { $0 != "Sources/Dish/UI/Pages/DiagnosticsPage.swift" }
        XCTAssertGreaterThan(files.count, 20, "the sweep must see the pages")
        for file in files {
            let offenders = try RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(regex, $0) }
            XCTAssertEqual(offenders, [], "V14: \(file) reads the whole facts; read the slice the page maps")
        }
    }

    func testAViewObservesOnlyTheModelAndTheNavigationStore() throws {
        let regex = try NSRegularExpression(pattern: #"@Environment\(\s*(\w+)\.self\s*\)"#)
        for file in RepoFiles.swiftFiles(under: "Sources/Dish") {
            let source = try RepoFiles.read(file)
            let observed = regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
                Range(match.range(at: 1), in: source).map { String(source[$0]) }
            }
            XCTAssertEqual(observed.filter { !Self.observable.contains($0) }, [], "V6: \(file) observes an engine object")
        }
    }

    func testNoViewBindsToOrObservesWithALegacyWrapper() throws {
        for file in RepoFiles.swiftFiles(under: "Sources/Dish") {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                Self.isCode(line) && Self.observationWrappers.contains { line.contains($0) }
            }
            XCTAssertEqual(offenders, [], "V6: state flows through the model's intents, never a binding to an engine object")
        }
    }

    func testAViewReadsOnlyTheModelsFactsAndIntents() throws {
        let known = try Self.modelFacts().union(Self.modelIntents())
        XCTAssertTrue(known.isSuperset(of: ["shellFacts", "startSetup", "setDeviceName"]), "the sweep must read AppModel")
        let regex = try NSRegularExpression(pattern: #"\bmodel\.(\w+)"#)
        for file in try viewFiles {
            let source = try RepoFiles.read(file).split(separator: "\n").map(String.init).filter(Self.isCode).joined(separator: "\n")
            let reads = regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
                Range(match.range(at: 1), in: source).map { String(source[$0]) }
            }
            XCTAssertEqual(Set(reads).subtracting(known).sorted(), [], "V8: \(file) reaches past the model's facts and intents")
        }
    }

    // MARK: - What the model offers

    private static var modelFiles: [String] {
        RepoFiles.swiftFiles(under: "Sources/DishEngine").filter { $0.hasPrefix("Sources/DishEngine/AppModel") }
    }

    /// Every `var` an `AppModel` file declares without `private`: the stored
    /// facts (set only by the engine, `private(set)` or `internal(set)`) and
    /// the computed ones its extensions derive, which a view may draw.
    private static func modelFacts() throws -> Set<String> {
        let declaration = #"^\s*(package\s+)?((private|internal)\(set\)\s+)?var\s+(\w+)"#
        return try modelFiles.reduce(into: Set<String>()) { all, file in
            try all.formUnion(names(in: RepoFiles.read(file), pattern: declaration, group: 4))
        }
    }

    /// Every function an `AppModel` file declares: the intents a view may call.
    private static func modelIntents() throws -> Set<String> {
        try modelFiles.reduce(into: Set<String>()) { all, file in
            try all.formUnion(names(in: RepoFiles.read(file), pattern: #"^\s*(package\s+)?(@discardableResult\s+)?func\s+(\w+)"#, group: 3))
        }
    }

    private static func names(in source: String, pattern: String, group: Int = 1) throws -> Set<String> {
        let regex = try NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
        let matches = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
        return Set(matches.compactMap { match in Range(match.range(at: group), in: source).map { String(source[$0]) } })
    }

    /// The rules this file enforces are the ones the documents name: the
    /// highest `V<n>` here is the end of the "V1 to V<n>" range they quote.
    func testTheDocumentsNameTheRangeOfRulesThisTestEnforces() throws {
        let source = try RepoFiles.read("Tests/ArchitectureTests/ViewPurityTests.swift")
        let regex = try NSRegularExpression(pattern: #"name: "V(\d+) |XCTAssertEqual\(offenders, \[\], "V(\d+): "#)
        let numbers = regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).flatMap { match in
            (1 ... 2).compactMap { Range(match.range(at: $0), in: source).flatMap { Int(source[$0]) } }
        }
        let enforced = try XCTUnwrap(numbers.max())
        for file in ["CONTRIBUTING.md", "Tests/PARITY.md", "docs/UI_CONTRACT.md"] {
            let text = try RepoFiles.read(file)
            let range = try NSRegularExpression(pattern: #"V1 (?:to|through|-) ?V(\d+)"#)
            for match in range.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let digits = try XCTUnwrap(Range(match.range(at: 1), in: text))
                let named = try XCTUnwrap(Int(text[digits]))
                XCTAssertEqual(named, enforced, "\(file) names rules V1 to V\(named); the test enforces V1 to V\(enforced)")
            }
        }
    }
}
