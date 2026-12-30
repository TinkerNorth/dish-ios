// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// A view is layout (CONTRIBUTING, "Touching the UI"): every file under
/// `Sources/Dish` and `Sources/DishTV` that declares or extends a `View` draws
/// a mapper's state and calls intents on narrow `@Observable` UI stores.
///
/// Enforced rules V1 to V15:
/// - V1 no clock: `Date()`, `TimelineView`. Every view.
/// - V2 no IO: `UIPasteboard`, `UIApplication`, `UserDefaults`, `URLSession`,
///   `Bundle.main`, `UIDevice`, `ProcessInfo.processInfo`, `UIScreen.main`. Every view.
/// - V3 no waiting: `Task.sleep`, `Timer.`, `DispatchQueue.`. Every view & all `Sources/DishTV/`.
/// - V4 no subscriptions: `.sink(`, `withObservationTracking`. Every view.
/// - V5 no formatting: `String(format:`, `.formatted(`, any `…Formatter`. Every view.
/// - V6 narrow stores observed: `@Environment(Type.self)` only from the 6 narrow
///   UI stores + `NavigationStore` (+ `TVShellState` on tvOS); never `AppModel`,
///   `AppContainer`, engine managers, or legacy observation wrappers.
/// - V7 no engine objects: `localNetwork.`, `preferences.`, `onboarding.`,
///   `appearance.`, `device.`, `streaming.`, `setupSource.`, `stores.`, `screen.`,
///   `wifi.`, `moonlight.`, `hub.`, `container.`, `coordinators.`. Every view.
/// - V8 store facts & intents only: every `<storeVar>.<member>` resolves to a
///   `package var` or `package func` on its declared `Sources/DishEngine/UIState/*Store.swift`.
/// - V9 no decision on stores: no `if`/`guard`/`switch`, ternary, or collection
///   lookup (`.first`/`.filter`/`.contains`/`.isEmpty`/`.count`/`.map`) on a store fact.
/// - V10 no token picked: ternary between `DishTheme`/`DishFont`/`Color.clear`. Pages.
/// - V11 no boolean rules: `&&`, `||`. Pages.
/// - V12 no fallback words: `??`, `.isEmpty ?`. Pages.
/// - V13 no window traits: `@Environment(\.horizontalSizeClass)`,
///   `@Environment(\.verticalSizeClass)`, `userInterfaceIdiom` outside the scene seams.
/// - V14 narrow slice discipline: no store vends and no view names a whole
///   (`shellFacts`, `screenPlayFacts`); `TVShellView` never reads `homePlayCardsFacts`;
///   Home & PC Detail pages never read `playOverlayFacts`.
/// - V15 view store-member budget: at most 20 distinct `<storeVar>.<member>` references
///   per view file across BOTH `Sources/Dish/` and `Sources/DishTV/`.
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
        "localNetwork", "preferences", "onboarding", "appearance", "device",
        "streaming", "setupSource", "stores", "screen", "wifi", "moonlight",
        "hub", "container", "coordinators"
    ]
    private static let storeTypes: Set = [
        "PlaySessionStore",
        "ConnectionsStore",
        "ControllersStore",
        "LibraryStore",
        "SettingsStore",
        "DiagnosticsStore"
    ]
    private static let observable = storeTypes.union(["NavigationStore"])
    private static let tvObservable = observable.union(["TVShellState"])
    private static let notViews = [
        "Sources/Dish/DishScene.swift",
        "Sources/Dish/Scene/",
        "Sources/Dish/UI/Shell/ShellEnvironment.swift"
    ]
    private static let tvNotViews = [
        "Sources/DishTV/DishTVScene.swift",
        "Sources/DishTV/Navigation/",
        "Sources/DishTV/TopShelf/",
        "Sources/DishTV/Play/TVPlayInputHost.swift",
        "Sources/DishTV/Play/TVDisplayModeController.swift",
        "Sources/DishTV/Play/TVPlayInputPolicy.swift"
    ]
    private static let components = [
        "Sources/Dish/UI/Kit/",
        "Sources/Dish/UI/Theme.swift",
        "Sources/DishTV/Kit/"
    ]
    private static let lookups = "first|filter|contains|isEmpty|count|map"
    private static let observationWrappers = ["@Bindable", "@ObservedObject", "@StateObject", "@EnvironmentObject"]
    private static let windowTraits = #"@Environment\(\s*\\\.(horizontalSizeClass|verticalSizeClass)\b|userInterfaceIdiom"#
    private static let maxStoreMembersPerView = 20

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
        Rule(
            name: "V7 no engine objects",
            pattern: #"(?<![\w.$"])("# + engineObjects.joined(separator: "|") + #")\."#,
            scope: .everyView
        ),
        Rule(name: "V10 no token picked", pattern: #"\?\s*(DishTheme\.\w+|DishFont\.\w+|Color\.clear)\s*:"#, scope: .pages),
        Rule(name: "V11 no boolean rules", pattern: #"&&|\|\|"#, scope: .pages),
        Rule(name: "V12 no fallback words", pattern: #"\?\?|\.isEmpty\s*\?"#, scope: .pages)
    ]

    // MARK: - View Discovery

    private static func declaresAView(_ source: String) -> Bool {
        source.range(of: #"(struct|extension)\s+\w+(<[^>]*>)?\s*:\s*([\w, ]*,\s*)?View\b"#, options: .regularExpression) != nil
    }

    private static func knownViewNames(under directory: String, excluding: [String]) throws -> Set<String> {
        let regex = try NSRegularExpression(pattern: #"\bstruct\s+(\w+)(?:<[^>]*>)?\s*:\s*([\w, ]*,\s*)?View\b"#)
        var names: Set<String> = []
        for file in RepoFiles.swiftFiles(under: directory) where !excluding.contains(where: { file.hasPrefix($0) }) {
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

    private static func discoverViews(under directory: String, excluding: [String], mapperPrefix: String) throws -> [String] {
        let known = try knownViewNames(under: directory, excluding: excluding)
        return try RepoFiles.swiftFiles(under: directory)
            .filter { file in !excluding.contains { file.hasPrefix($0) } }
            .filter { file in
                let source = try RepoFiles.read(file)
                if declaresAView(source) {
                    return true
                }
                guard !file.hasPrefix(mapperPrefix) else { return false }
                return try extendsKnownView(source, knownViews: known)
            }
    }

    private var viewFiles: [String] {
        get throws {
            try Self.discoverViews(under: "Sources/Dish", excluding: Self.notViews, mapperPrefix: "Sources/Dish/UI/Mappers/")
        }
    }

    private var tvViewFiles: [String] {
        get throws {
            try Self.discoverViews(under: "Sources/DishTV", excluding: Self.tvNotViews, mapperPrefix: "Sources/DishTV/Mappers/")
        }
    }

    private var allViewFiles: [String] {
        get throws {
            try viewFiles + tvViewFiles
        }
    }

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

    // MARK: - The Rules (V1–V15)

    func testTheSweepSeesThePagesAndNotTheScenes() throws {
        let dish = try viewFiles
        let tv = try tvViewFiles
        XCTAssertGreaterThan(dish.count, 20, "the sweep must cover Dish views")
        XCTAssertGreaterThan(tv.count, 10, "the sweep must cover DishTV views")
        XCTAssertTrue(dish.contains("Sources/Dish/UI/Shell/ShellView.swift"))
        XCTAssertTrue(tv.contains("Sources/DishTV/TVShellView.swift"))
        XCTAssertEqual(dish.filter { file in Self.notViews.contains { file.hasPrefix($0) } }, [])
        XCTAssertEqual(tv.filter { file in Self.tvNotViews.contains { file.hasPrefix($0) } }, [])
    }

    func testDishAndDishTvViewsBreakNoPurityRule() throws {
        let files = try allViewFiles
        for rule in Self.rules {
            XCTAssertEqual(try offenders(of: rule, in: files), [], "\(rule.name): see CONTRIBUTING, Touching the UI")
        }
        let v3Regex = try NSRegularExpression(pattern: #"Task\.sleep|\bTimer\.|DispatchQueue\."#)
        var tvAllV3: [String] = []
        for file in RepoFiles.swiftFiles(under: "Sources/DishTV") {
            let hits = try RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(v3Regex, $0) }
            tvAllV3.append(contentsOf: hits)
        }
        XCTAssertEqual(tvAllV3, [], "V3 no waiting: Sources/DishTV must contain zero Task.sleep, Timer, or DispatchQueue timers")
    }

    func testOnlyTheSceneReadsTheWindowsTraits() throws {
        let regex = try NSRegularExpression(pattern: Self.windowTraits)
        let files = RepoFiles.swiftFiles(under: "Sources/Dish").filter { file in !Self.notViews.contains { file.hasPrefix($0) } }
        XCTAssertGreaterThan(files.count, 20, "the sweep must see the whole UI library")
        for file in files {
            let offenders = try RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(regex, $0) }
            XCTAssertEqual(offenders, [], "V13: \(file) reads the window's traits; take `windowFacts` from the environment")
        }
    }

    func testViewsObserveOnlyNarrowUiStoresAndNavigationState() throws {
        let envRegex = try NSRegularExpression(pattern: #"@Environment\(\s*(\w+)\.self\s*\)"#)
        for (root, allowed) in [("Sources/Dish", Self.observable), ("Sources/DishTV", Self.tvObservable)] {
            for file in RepoFiles.swiftFiles(under: root) {
                let source = try RepoFiles.read(file)
                let observed = envRegex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
                    Range(match.range(at: 1), in: source).map { String(source[$0]) }
                }
                let offenders = observed.filter { !allowed.contains($0) }
                XCTAssertEqual(offenders, [], "V6: \(file) observes disallowed environment type")
                let legacy = try RepoFiles.offendingLines(in: file) { line in
                    Self.isCode(line) && Self.observationWrappers.contains { line.contains($0) }
                }
                XCTAssertEqual(legacy, [], "V6: \(file) uses legacy observation wrapper")
            }
        }
    }

    func testViewsReadOnlyDeclaredStoreFactsAndIntentsAndMakeNoDecisionsOnThem() throws {
        let storeMembers = try Self.loadStoreMembers()
        XCTAssertEqual(storeMembers.count, 6, "UIState must expose exactly 6 narrow *Store.swift files")
        let envVarRegex = try NSRegularExpression(pattern: #"@Environment\(\s*(\w+)\.self\s*\)\s*(?:private\s+)?var\s+(\w+)"#)
        var v8Offenders: [String] = []
        var v9Offenders: [String] = []
        for file in try allViewFiles {
            let source = try RepoFiles.read(file)
            let storeVars = Self.boundStoreVars(in: source, regex: envVarRegex)
            let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            for (idx, line) in lines.enumerated() where Self.isCode(line) {
                for (varName, storeType) in storeVars {
                    let allowed = storeMembers[storeType] ?? []
                    let readRegex = try NSRegularExpression(pattern: #"\b"# + varName + #"\.(\w+)"#)
                    for match in readRegex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                        if let range = Range(match.range(at: 1), in: line) {
                            let member = String(line[range])
                            if !allowed.contains(member) {
                                v8Offenders.append("\(file):\(idx + 1): \(varName).\(member) not on \(storeType)")
                            }
                        }
                    }
                    let v9Regex = try NSRegularExpression(
                        pattern: #"\b(if|guard|switch)\b.*\b"# + varName + #"\.\w+\b(?!\()|\b"#
                            + varName + #"\.[\w.]+\s+\?\s|\b"#
                            + varName + #"\.\w+(\.\w+)*\.("# + Self.lookups + #")\b"#
                    )
                    if Self.matches(v9Regex, line) {
                        v9Offenders.append("\(file):\(idx + 1): \(line.trimmingCharacters(in: .whitespaces))")
                    }
                }
            }
        }
        XCTAssertEqual(v8Offenders, [], "V8: views may read only package vars/funcs on their declared UI stores")
        XCTAssertEqual(v9Offenders, [], "V9: views must make no domain decision directly on store facts")
    }

    func testViewsRespectNarrowSliceDiscipline() throws {
        let wholeFacts = try NSRegularExpression(pattern: #"\b(shellFacts|screenPlayFacts)\b"#)
        var offenders: [String] = []
        for file in try allViewFiles + RepoFiles.swiftFiles(under: "Sources/DishEngine/UIState") {
            try offenders.append(contentsOf: RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(wholeFacts, $0) })
        }
        let tvShell = "Sources/DishTV/TVShellView.swift"
        try offenders.append(contentsOf: RepoFiles.offendingLines(in: tvShell) {
            Self.isCode($0) && $0.contains("homePlayCardsFacts")
        })
        for file in [
            "Sources/Dish/UI/Pages/HomePage.swift",
            "Sources/DishTV/Pages/TVHomeView.swift",
            "Sources/Dish/UI/Pages/PcDetailPage.swift",
            "Sources/DishTV/Pages/TVConnectionDetailView.swift"
        ] {
            try offenders.append(contentsOf: RepoFiles.offendingLines(in: file) {
                Self.isCode($0) && $0.contains("playOverlayFacts")
            })
        }
        XCTAssertEqual(offenders, [], "V14: no store vends and no view reads a whole; a view reads only its own narrow slice")
    }

    func testViewsStayWithinDistinctStoreMemberBudget() throws {
        let envVarRegex = try NSRegularExpression(pattern: #"@Environment\(\s*(\w+)\.self\s*\)\s*(?:private\s+)?var\s+(\w+)"#)
        var offenders: [String] = []
        for file in try allViewFiles {
            let source = try RepoFiles.read(file)
            let storeVars = Self.boundStoreVars(in: source, regex: envVarRegex)
            var distinct: Set<String> = []
            for line in source.split(separator: "\n").map(String.init) where Self.isCode(line) {
                for varName in storeVars.keys {
                    let regex = try NSRegularExpression(pattern: #"\b"# + varName + #"\.(\w+)"#)
                    for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                        if let range = Range(match.range(at: 1), in: line) {
                            distinct.insert("\(varName).\(line[range])")
                        }
                    }
                }
            }
            if distinct.count > Self.maxStoreMembersPerView {
                offenders.append("\(file): \(distinct.count) distinct store members > \(Self.maxStoreMembersPerView)")
            }
        }
        XCTAssertEqual(offenders, [], "V15: each view file may reference at most 20 distinct store members")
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

private extension ViewPurityTests {
    static func boundStoreVars(in source: String, regex: NSRegularExpression) -> [String: String] {
        var map: [String: String] = [:]
        for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            if let typeRange = Range(match.range(at: 1), in: source),
               let varRange = Range(match.range(at: 2), in: source)
            {
                let typeName = String(source[typeRange])
                if storeTypes.contains(typeName) {
                    map[String(source[varRange])] = typeName
                }
            }
        }
        return map
    }

    static func loadStoreMembers() throws -> [String: Set<String>] {
        let storeFiles = RepoFiles.swiftFiles(under: "Sources/DishEngine/UIState").filter { $0.hasSuffix("Store.swift") }
        let varRegex = try NSRegularExpression(
            pattern: #"^\s*(package\s+)?((private|internal)\(set\)\s+)?var\s+(\w+)"#,
            options: .anchorsMatchLines
        )
        let funcRegex = try NSRegularExpression(
            pattern: #"^\s*(@discardableResult\s+)?(package\s+)?func\s+(\w+)"#,
            options: .anchorsMatchLines
        )
        var result: [String: Set<String>] = [:]
        for file in storeFiles {
            let storeName = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
            let source = try RepoFiles.read(file)
            var members: Set<String> = []
            for match in varRegex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                if let range = Range(match.range(at: 4), in: source) {
                    members.insert(String(source[range]))
                }
            }
            for match in funcRegex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                if let range = Range(match.range(at: 3), in: source) {
                    members.insert(String(source[range]))
                }
            }
            result[storeName] = members
        }
        return result
    }
}
