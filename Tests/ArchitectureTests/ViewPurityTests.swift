// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// A view is layout (CONTRIBUTING, "Touching the UI"): every file under
/// `Sources/Dish` and `Sources/DishTV` that declares or extends a `View` draws
/// a mapper's state and calls intents on narrow `@Observable` UI stores.
///
/// Enforced rules V1 to V15 (V8, V9 and V15, and V11 and V12 for the files
/// that hold a store without being a view, are in `StoreUsePurityTests`):
/// - V1 no clock: `Date()`, `TimelineView`. Every view.
/// - V2 no IO: `UIPasteboard`, `UIApplication`, `UserDefaults`, `URLSession`,
///   `Bundle.main`, `UIDevice`, `ProcessInfo.processInfo`, `UIScreen.main`. Every view.
/// - V3 no waiting: `Task.sleep`, `Timer.`, `DispatchQueue.`. Every view & all `Sources/DishTV/`.
/// - V4 no subscriptions: `.sink(`, `withObservationTracking`. Every view.
/// - V5 no formatting: `String(format:`, `.formatted(`, any `…Formatter`. Every view.
/// - V6 narrow stores observed: `@Environment(Type.self)` only from the 6 narrow
///   UI stores + `NavigationStore` (+ `TVShellState` on tvOS); never `AppModel`,
///   `AppContainer`, engine managers, or legacy observation wrappers.
/// - V7 no engine objects: the identifiers in `engineObjects`, each followed
///   by a dot (`network.`, `container.`, `store.`, ...). Every view.
/// - V10 no token picked: ternary between `DishTheme`/`DishFont`/`Color.clear`. Pages.
/// - V11 no boolean rules: `&&`, `||`. Pages.
/// - V12 no fallback words: `??`, `.isEmpty ?`. Pages.
/// - V13 no window traits: `@Environment(\.horizontalSizeClass)`,
///   `@Environment(\.verticalSizeClass)`, `userInterfaceIdiom` outside the scene seams.
/// - V14 narrow slice discipline: no store vends and no view names a whole
///   (`shellFacts`, `screenPlayFacts`); `TVShellView` never reads `homePlayCardsFacts`;
///   Home & PC Detail pages never read `playOverlayFacts`.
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

    static let engineObjects = [
        "localNetwork", "preferences", "onboarding", "appearance", "device",
        "streaming", "setupSource", "stores", "screen", "wifi", "moonlight",
        "hub", "container", "coordinators", "network", "diagnostics",
        "diagnosticsLog", "mediaHost", "multiStream", "restGateway", "closeWatch",
        "castController", "reconfigurator", "settings", "pads", "input", "store"
    ]
    static let observable = ViewSweep.storeTypes.union(["NavigationStore"])
    static let tvObservable = observable.union(["TVShellState"])
    private static let observationWrappers = ["@Bindable", "@ObservedObject", "@StateObject", "@EnvironmentObject"]
    private static let windowTraits = #"@Environment\(\s*\\\.(horizontalSizeClass|verticalSizeClass)\b|userInterfaceIdiom"#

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
        Rule(name: "V11 no boolean rules", pattern: ViewSweep.booleanRules, scope: .pages),
        Rule(name: "V12 no fallback words", pattern: ViewSweep.fallbackWords, scope: .pages)
    ]

    private static func applies(_ rule: Rule, to file: String) -> Bool {
        let isComponent = ViewSweep.components.contains { file.hasPrefix($0) }
        switch rule.scope {
        case .everyView: return true
        case .pages: return !isComponent
        }
    }

    private func offenders(of rule: Rule, in files: [String]) throws -> [String] {
        let regex = try NSRegularExpression(pattern: rule.pattern)
        return try files.filter { Self.applies(rule, to: $0) }.flatMap { file in
            try RepoFiles.offendingLines(in: file) { ViewSweep.isCode($0) && ViewSweep.matches(regex, $0) }
        }
    }

    // MARK: - The Rules

    func testTheSweepSeesThePagesAndNotTheScenes() throws {
        let dish = try ViewSweep.viewFiles()
        let tv = try ViewSweep.tvViewFiles()
        XCTAssertGreaterThan(dish.count, 20, "the sweep must cover Dish views")
        XCTAssertGreaterThan(tv.count, 10, "the sweep must cover DishTV views")
        XCTAssertTrue(dish.contains("Sources/Dish/UI/Shell/ShellView.swift"))
        XCTAssertTrue(tv.contains("Sources/DishTV/TVShellView.swift"))
    }

    /// The scene seams are left out of the sweep before it looks for views,
    /// so a view declared in one would be read by no rule.
    func testTheSceneSeamsDeclareNoView() throws {
        let seams = ViewSweep.sceneSeamFiles()
        XCTAssertGreaterThan(seams.count, 10, "the seams of both libraries must be found")
        let views = try seams.filter { try ViewSweep.declaresAView(RepoFiles.read($0)) }
        XCTAssertEqual(views, [], "a view belongs outside the scene seams, where V1 to V15 read it")
    }

    func testDishAndDishTvViewsBreakNoPurityRule() throws {
        let files = try ViewSweep.allViewFiles()
        for rule in Self.rules {
            XCTAssertEqual(try offenders(of: rule, in: files), [], "\(rule.name): see CONTRIBUTING, Touching the UI")
        }
        let v3Regex = try NSRegularExpression(pattern: #"Task\.sleep|\bTimer\.|DispatchQueue\."#)
        var tvAllV3: [String] = []
        for file in RepoFiles.swiftFiles(under: "Sources/DishTV") {
            let hits = try RepoFiles.offendingLines(in: file) { ViewSweep.isCode($0) && ViewSweep.matches(v3Regex, $0) }
            tvAllV3.append(contentsOf: hits)
        }
        XCTAssertEqual(tvAllV3, [], "V3 no waiting: Sources/DishTV must contain zero Task.sleep, Timer, or DispatchQueue timers")
    }

    func testOnlyTheSceneReadsTheWindowsTraits() throws {
        let regex = try NSRegularExpression(pattern: Self.windowTraits)
        let files = RepoFiles.swiftFiles(under: "Sources/Dish").filter { file in !ViewSweep.notViews.contains { file.hasPrefix($0) } }
        XCTAssertGreaterThan(files.count, 20, "the sweep must see the whole UI library")
        for file in files {
            let offenders = try RepoFiles.offendingLines(in: file) { ViewSweep.isCode($0) && ViewSweep.matches(regex, $0) }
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
                    ViewSweep.isCode(line) && Self.observationWrappers.contains { line.contains($0) }
                }
                XCTAssertEqual(legacy, [], "V6: \(file) uses legacy observation wrapper")
            }
        }
    }

    func testViewsRespectNarrowSliceDiscipline() throws {
        let wholeFacts = try NSRegularExpression(pattern: #"\b(shellFacts|screenPlayFacts)\b"#)
        var offenders: [String] = []
        for file in try ViewSweep.allViewFiles() + RepoFiles.swiftFiles(under: "Sources/DishEngine/UIState") {
            try offenders.append(contentsOf: RepoFiles.offendingLines(in: file) {
                ViewSweep.isCode($0) && ViewSweep.matches(wholeFacts, $0)
            })
        }
        let tvShell = "Sources/DishTV/TVShellView.swift"
        try offenders.append(contentsOf: RepoFiles.offendingLines(in: tvShell) {
            ViewSweep.isCode($0) && $0.contains("homePlayCardsFacts")
        })
        for file in [
            "Sources/Dish/UI/Pages/HomePage.swift",
            "Sources/DishTV/Pages/TVHomeView.swift",
            "Sources/Dish/UI/Pages/PcDetailPage.swift",
            "Sources/DishTV/Pages/TVConnectionDetailView.swift"
        ] {
            try offenders.append(contentsOf: RepoFiles.offendingLines(in: file) {
                ViewSweep.isCode($0) && $0.contains("playOverlayFacts")
            })
        }
        XCTAssertEqual(offenders, [], "V14: no store vends and no view reads a whole; a view reads only its own narrow slice")
    }

    /// The rules this file and `StoreUsePurityTests` enforce are the ones the
    /// documents name: the highest `V<n>` in the two is the end of the
    /// "V1 to V<n>" range they quote.
    func testTheDocumentsNameTheRangeOfRulesTheseTestsEnforce() throws {
        let source = try ["ViewPurityTests", "StoreUsePurityTests"]
            .map { try RepoFiles.read("Tests/ArchitectureTests/\($0).swift") }
            .joined(separator: "\n")
        let regex = try NSRegularExpression(pattern: #"name: "V(\d+) |, "V(\d+): "#)
        let numbers = (1 ... 2).flatMap { ViewSweep.captures(regex, group: $0, in: source) }.compactMap { Int($0) }
        let enforced = try XCTUnwrap(numbers.max())
        XCTAssertEqual(Set(numbers), Set(1 ... enforced), "every rule from V1 to V\(enforced) is enforced by one of the two tests")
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

    /// The contract's table is where a contributor reads what V6 allows and
    /// what V7 bans, so its two rows name exactly what the lists above hold.
    func testTheContractListsWhatV6AllowsAndWhatV7Bans() throws {
        let contract = try RepoFiles.read("docs/UI_CONTRACT.md")
        let typeName = try NSRegularExpression(pattern: #"^[A-Z]\w+$"#)
        let wrapper = try NSRegularExpression(pattern: #"^@\w+$"#)
        let v6 = try Self.codeSpans(ofRow: "V6", in: contract)
        XCTAssertEqual(Set(v6.filter { ViewSweep.matches(typeName, $0) }), Self.tvObservable, "V6: the types a view may observe")
        XCTAssertEqual(Set(v6.filter { ViewSweep.matches(wrapper, $0) }), Set(Self.observationWrappers), "V6: the wrappers no file uses")
        let v7 = try Self.codeSpans(ofRow: "V7", in: contract).filter { $0.hasSuffix(".") }.map { String($0.dropLast()) }
        XCTAssertEqual(Set(v7), Set(Self.engineObjects), "V7: the identifiers no view names")
    }

    private static func codeSpans(ofRow rule: String, in contract: String) throws -> [String] {
        let row = try XCTUnwrap(contract.split(separator: "\n").first { $0.hasPrefix("| \(rule) |") }, "the contract has no \(rule) row")
        return try ViewSweep.captures(NSRegularExpression(pattern: "`([^`]+)`"), group: 1, in: String(row))
    }
}
