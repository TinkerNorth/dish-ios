// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// A store is read the same way wherever it is held (docs/UI_CONTRACT.md,
/// "View purity"): by a view that injects it, or by an action router
/// that is handed it. The sweep finds a store by its type, so moving a call
/// out of a view and into a router moves it nowhere the rules cannot see.
///
/// - V8 store facts & intents only: every `<store>.<member>` is a `var` or
///   `func` its `Sources/DishEngine/UIState/*Store.swift` declares, and a
///   store keeps the name it was bound to. Every file that holds a store.
/// - V9 no decision on a store fact, under the store's name or under another:
///   `FactUseSweep` says what a decision is and which names it follows. Every
///   file that holds a store, and every view, which may be handed a fact.
/// - V11 no boolean rules and V12 no fallback words reach the routers too.
/// - V15 store-member budget: at most 20 distinct `<store>.<member>` per file
///   that holds a store, a router counted on its own like a view.
final class StoreUsePurityTests: XCTestCase {

    private static let maxStoreMembersPerFile = 20

    /// The files above the budget, each at the count it stands at. A count
    /// only goes down, and the entry goes when the file is within the budget.
    private static let storeMemberBudgetRatchet: [String: Int] = [:]

    private static let routers = [
        "Sources/Dish/UI/Pages/ConnectionActionRouter.swift",
        "Sources/Dish/UI/Pages/ControllerActionRouter.swift",
        "Sources/Dish/UI/Play/PlayActionRouter.swift",
        "Sources/DishTV/Play/TVPlayActionRouter.swift"
    ]
    private static let pageReports: Set = ["pageAppeared", "pageDisappeared"]

    private struct Holder {
        let file: String
        let source: String
        let bindings: [String: String]

        var codeLines: [(number: Int, text: String)] {
            source.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                .map { (number: $0.offset + 1, text: String($0.element)) }
                .filter { ViewSweep.isCode($0.text) }
        }
    }

    private func holders() throws -> [Holder] {
        try ViewSweep.storeHolderFiles().map { file in
            let source = try RepoFiles.read(file)
            return try Holder(file: file, source: source, bindings: ViewSweep.storeBindings(in: source))
        }
    }

    func testTheSweepSeesTheViewsAndTheRoutersThatHoldAStore() throws {
        let files = try ViewSweep.storeHolderFiles()
        XCTAssertGreaterThan(files.count, 40, "the sweep must cover the views that inject a store")
        XCTAssertTrue(files.contains("Sources/Dish/UI/Play/PlayCover.swift"))
        XCTAssertTrue(files.contains("Sources/DishTV/Play/TVPlayCover.swift"))
        for router in Self.routers {
            XCTAssertTrue(files.contains(router), "\(router) is handed a store, so the store rules must read it")
        }
    }

    func testStoreHoldersReadOnlyDeclaredStoreFactsAndIntents() throws {
        let storeMembers = try ViewSweep.storeMembers()
        XCTAssertEqual(storeMembers.count, 6, "UIState must expose exactly 6 narrow *Store.swift files")
        var offenders: [String] = []
        for holder in try holders() {
            for (name, storeType) in holder.bindings {
                let declared = storeMembers[storeType] ?? []
                let reads = try NSRegularExpression(pattern: #"\b"# + name + #"\.(\w+)"#)
                for line in holder.codeLines {
                    let undeclared = ViewSweep.captures(reads, group: 1, in: line.text).filter { !declared.contains($0) }
                    offenders += undeclared.map { "\(holder.file):\(line.number): \(name).\($0) not on \(storeType)" }
                }
            }
        }
        XCTAssertEqual(offenders, [], "V8: a store is read only through the vars and funcs its UIState file declares")
    }

    /// A store under a second name (`let store = libraryStore`) is one the
    /// rules below would not find.
    func testAStoreKeepsTheNameItWasBoundTo() throws {
        let alias = try NSRegularExpression(
            pattern: #"\b(?:let|var)\s+(\w+)\s*=\s*(\w+)\s*$|\[\s*(?:weak\s+|unowned\s+)?(\w+)\s*=\s*(\w+)\s*[\],]"#
        )
        var offenders: [String] = []
        for holder in try holders() {
            for line in holder.codeLines {
                for match in alias.matches(in: line.text, range: NSRange(line.text.startIndex..., in: line.text)) {
                    let groups = (1 ... 4).map { Range(match.range(at: $0), in: line.text).map { String(line.text[$0]) } }
                    let renamed = [(groups[0], groups[1]), (groups[2], groups[3])].contains { newName, bound in
                        guard let newName, let bound else { return false }
                        return holder.bindings[bound] != nil && newName != bound
                    }
                    if renamed {
                        offenders.append("\(holder.file):\(line.number): \(line.text.trimmingCharacters(in: .whitespaces))")
                    }
                }
            }
        }
        XCTAssertEqual(offenders, [], "V8: use a store by the name it was bound to; capture it as `[libraryStore]`, not under another name")
    }

    func testNoViewAndNoStoreHolderDecidesOnAStoreFact() throws {
        let models = try FactUseSweep.readModels()
        XCTAssertGreaterThan(models.structs.count, 40, "the sweep must find the engine's read-model structs")
        XCTAssertGreaterThan(models.enums.count, 3, "the sweep must find the engine's read-model enums")
        var offenders: [String] = []
        for file in try Set(ViewSweep.storeHolderFiles() + ViewSweep.allViewFiles()).sorted() {
            let source = try RepoFiles.read(file)
            let stores = try Set(ViewSweep.storeBindings(in: source).keys)
            offenders += try FactUseSweep.decisions(
                in: source,
                stores: stores,
                factTypes: models.structs,
                enumFactTypes: models.enums
            ).map { "\(file):\($0)" }
        }
        XCTAssertEqual(offenders, [], "V9: no decision on a store fact, whatever it is called; the mapper or engine decides")
    }

    func testTheRoutersKeepNoBooleanRuleAndNoFallbackWord() throws {
        let views = try Set(ViewSweep.allViewFiles())
        let routers = try ViewSweep.storeHolderFiles().filter { !views.contains($0) }
        for (name, pattern) in [("V11 no boolean rules", ViewSweep.booleanRules), ("V12 no fallback words", ViewSweep.fallbackWords)] {
            let regex = try NSRegularExpression(pattern: pattern)
            let offenders = try routers.flatMap { file in
                try RepoFiles.offendingLines(in: file) { ViewSweep.isCode($0) && ViewSweep.matches(regex, $0) }
            }
            XCTAssertEqual(offenders, [], "\(name): a file that holds a store without being a view is read like a page")
        }
    }

    func testStoreHoldersStayWithinTheDistinctStoreMemberBudget() throws {
        var offenders: [String] = []
        var stale: [String] = []
        for holder in try holders() {
            let count = try ViewSweep.storeMemberReads(in: holder.source).count
            let recorded = Self.storeMemberBudgetRatchet[holder.file]
            let allowed = recorded ?? Self.maxStoreMembersPerFile
            if count > allowed {
                offenders.append("\(holder.file): \(count) distinct store members > \(allowed)")
            }
            if let recorded, count < recorded {
                stale.append("\(holder.file): now \(count), recorded at \(recorded)")
            }
        }
        XCTAssertEqual(offenders, [], "V15: each file that holds a store may reference at most 20 distinct store members")
        XCTAssertEqual(stale, [], "V15: lower the recorded count, or remove it once the file is within the budget")
    }

    /// A recorded file that was renamed, deleted or no longer holds a store
    /// would never be counted, so its entry would stand for nothing.
    func testEveryRecordedBudgetEntryNamesAFileThatHoldsAStore() throws {
        let holders = try ViewSweep.storeHolderFiles()
        XCTAssertEqual(Self.unheldEntries(of: Self.storeMemberBudgetRatchet, holders: holders), [])
        XCTAssertEqual(
            Self.unheldEntries(of: ["Sources/Dish/UI/Play/Gone.swift": 21], holders: ["Sources/Dish/UI/Play/PlayCover.swift"]),
            ["Sources/Dish/UI/Play/Gone.swift"],
            "the check must name an entry no holder answers to"
        )
    }

    private static func unheldEntries(of recorded: [String: Int], holders: [String]) -> [String] {
        recorded.keys.filter { !holders.contains($0) }.sorted()
    }

    /// The contract's V15 row is where a contributor reads the budget and
    /// which files stand above it, so it names exactly what this test holds.
    func testTheContractNamesTheBudgetAndTheFilesRecordedAboveIt() throws {
        let contract = try RepoFiles.read("docs/UI_CONTRACT.md")
        let row = try XCTUnwrap(contract.split(separator: "\n").first { $0.hasPrefix("| V15 |") }, "the contract has no V15 row")
        let budget = try NSRegularExpression(pattern: #"more than (\d+) distinct"#)
        XCTAssertEqual(ViewSweep.captures(budget, group: 1, in: String(row)), ["\(Self.maxStoreMembersPerFile)"], "V15: the budget")
        let recorded = Self.storeMemberBudgetRatchet.map { "\(URL(fileURLWithPath: $0.key).lastPathComponent), \($0.value)" }
        XCTAssertEqual(try Set(Self.recordedCounts(in: contract)), Set(recorded), "V15: the files recorded above the budget")
        XCTAssertEqual(
            try Self.recordedCounts(in: "(`PlayActionRouter.swift`, 26) and `PlayActionRouter` stands recorded at 26"),
            ["PlayActionRouter.swift, 26", "PlayActionRouter.swift, 26"],
            "the check must read both ways the contract words a recorded count"
        )
    }

    /// Every `File.swift, N` and `File stands recorded at N` in `text`, as "File.swift, N".
    private static func recordedCounts(in text: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: #"`(\w+)\.swift`, (\d+)|`(\w+)` stands recorded at (\d+)"#)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            let groups = (1 ... 4).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
            return "\(groups[0])\(groups[2]).swift, \(groups[1])\(groups[3])"
        }
    }

    /// A page reports its appearance through a store it reads for its own
    /// facts; a store injected for that report alone is one observed for nothing.
    func testNoFileHoldsAStoreOnlyToReportItsPage() throws {
        var offenders: [String] = []
        for holder in try holders() {
            let reads = try ViewSweep.storeMemberReads(in: holder.source)
            for name in holder.bindings.keys.sorted() {
                let members = Set(reads.filter { $0.hasPrefix(name + ".") }.map { String($0.dropFirst(name.count + 1)) })
                if !members.isEmpty, members.isSubset(of: Self.pageReports) {
                    offenders.append("\(holder.file): \(name) is held only for \(members.sorted().joined(separator: ", "))")
                }
            }
        }
        XCTAssertEqual(offenders, [], "report the page through a store the file already reads; every store that fronts a page offers it")
    }
}
