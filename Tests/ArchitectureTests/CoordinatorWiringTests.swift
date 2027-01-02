// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Every optional cross-coordinator hook declared under
/// `Sources/DishEngine/Coordinators/` is wired on its exact coordinator in
/// `AppContainerCoordinatorWiring.swift` (or documented as a scene hook wired
/// by both app scenes). Dropping a hook assignment on one coordinator—even
/// when another coordinator uses the same hook name—or adding an unwired hook
/// fails here immediately.
final class CoordinatorWiringTests: XCTestCase {

    private static let coordinatorsDir = "Sources/DishEngine/Coordinators"
    private static let wiringFile = "Sources/DishEngine/AppContainerCoordinatorWiring.swift"
    private static let containerWiringFile = "Sources/DishEngine/AppContainerWiring.swift"

    /// External hooks assigned by the scenes through `AppContainer` rather
    /// than inside `wireDomainCoordinators`.
    private static let sceneHooks: [String: [String]] = [
        "ConnectionsCoordinator.onHostForgotten": [
            "Sources/Dish/DishScene.swift",
            "Sources/DishTV/DishTVScene.swift"
        ]
    ]

    func testEveryCoordinatorHookIsWiredOnItsOwnerInAppContainerCoordinatorWiring() throws {
        let sources = try Self.coordinatorSources()
        let declared = try Self.declaredHooks(in: sources)
        XCTAssertGreaterThan(declared.count, 50, "the scan must see the cross-coordinator hooks")

        let owners = try Self.coordinatorOwners(
            containerWiring: SwiftLexStripper.strip(RepoFiles.read(Self.containerWiringFile)),
            coordinatorSources: sources
        )
        let wiringCode = try SwiftLexStripper.strip(RepoFiles.read(Self.wiringFile))
        let wired = try Self.wiredHooks(in: wiringCode, owners: owners)

        var missing: [String] = []
        for hook in declared.sorted() {
            if let scenes = Self.sceneHooks[hook] {
                let member = hook.split(separator: ".").last.map(String.init) ?? hook
                for scene in scenes {
                    let sceneCode = try SwiftLexStripper.strip(RepoFiles.read(scene))
                    XCTAssertTrue(sceneCode.contains(".\(member) ="), "\(hook) must be wired in \(scene)")
                }
                continue
            }
            if !wired.contains(hook) {
                missing.append(hook)
            }
        }
        XCTAssertEqual(missing, [], "wire every coordinator hook in \(Self.wiringFile)")

        let staleSceneHooks = Set(Self.sceneHooks.keys).subtracting(declared).sorted()
        XCTAssertEqual(staleSceneHooks, [], "remove retired scene hooks from sceneHooks")
    }

    func testInstallIdentitySettlesBeforeStoresInNetworkStack() throws {
        let code = try SwiftLexStripper.strip(RepoFiles.read("Sources/DishEngine/Network/NetworkStack.swift"))
        let settleCall = try XCTUnwrap(code.range(of: "Self.settleIdentity("))
        let connectionStore = try XCTUnwrap(code.range(of: "ConnectionStore("))
        let moonlightHostStore = try XCTUnwrap(code.range(of: "MoonlightHostStore("))
        XCTAssertLessThan(settleCall.lowerBound, connectionStore.lowerBound, "InstallIdentity must settle before ConnectionStore")
        XCTAssertLessThan(settleCall.lowerBound, moonlightHostStore.lowerBound, "InstallIdentity must settle before MoonlightHostStore")
        XCTAssertTrue(code.contains("InstallIdentity(") && code.contains(").settle()"))
    }

    func testDroppingASharedNameHookOrAddingAnUnwiredHookIsCaughtPerOwner() throws {
        let declared = try Self.declaredHooks(in: Self.sampleCoordinatorSources)
        XCTAssertEqual(
            declared.sorted(),
            [
                "AlphaCoordinator.onDirect",
                "AlphaCoordinator.onExtra",
                "AlphaCoordinator.onShared",
                "AlphaCoordinator.readValue",
                "BetaCoordinator.onShared"
            ]
        )

        let owners = ["alpha": "AlphaCoordinator", "beta": "BetaCoordinator"]
        let completeWiring = """
        c.alpha.wire { hooks in
            hooks.onShared = { }
            hooks.readValue = { 0 }
        }
        c.alpha.onDirect = { _ in }
        c.alpha.wire(onExtra: { })
        c.beta.wire { hooks in
            hooks.onShared = { }
        }
        """
        XCTAssertEqual(try Self.wiredHooks(in: completeWiring, owners: owners), declared)

        let droppedSharedOnBeta = """
        c.alpha.wire { hooks in
            hooks.onShared = { }
            hooks.readValue = { 0 }
        }
        c.alpha.onDirect = { _ in }
        c.alpha.wire(onExtra: { })
        c.beta.wire { _ in }
        """
        let wiredPartial = try Self.wiredHooks(in: droppedSharedOnBeta, owners: owners)
        XCTAssertTrue(wiredPartial.contains("AlphaCoordinator.onShared"))
        XCTAssertFalse(wiredPartial.contains("BetaCoordinator.onShared"))
    }

    private static let sampleCoordinatorSources: [String: String] = [
        "Sources/DishEngine/Coordinators/AlphaCoordinator.swift": """
        final class AlphaCoordinator {
            struct Hooks {
                var onShared: (@MainActor () -> Void)?
                var readValue: (@MainActor () -> Int)?
            }
            var onDirect: (@MainActor (String) -> Void)?
            private var onInternal: (@MainActor () -> Void)?
            func wire(onExtra: @escaping @MainActor () -> Void) {}
        }
        """,
        "Sources/DishEngine/Coordinators/BetaCoordinator.swift": """
        final class BetaCoordinator {
            struct Hooks {
                var onShared: (@MainActor () -> Void)?
            }
        }
        """
    ]

    private static func coordinatorSources() throws -> [String: String] {
        try Dictionary(
            uniqueKeysWithValues: RepoFiles.swiftFiles(under: coordinatorsDir).map { try ($0, RepoFiles.read($0)) }
        )
    }

    /// Maps `DomainCoordinators` paths (`"connections"`, `"surface.facts"`, …)
    /// to the concrete coordinator type names declared in the repo.
    private static func coordinatorOwners(
        containerWiring: String,
        coordinatorSources: [String: String]
    ) throws -> [String: String] {
        let base = try structLetProperties(named: "DomainCoordinators", in: containerWiring)
        var owners = base
        for (prop, typeName) in base {
            for raw in coordinatorSources.values {
                let stripped = SwiftLexStripper.strip(raw)
                let nested = try typeLetProperties(named: typeName, in: stripped)
                for (subProp, subType) in nested {
                    owners["\(prop).\(subProp)"] = subType
                }
            }
        }
        return owners
    }

    private static func structLetProperties(named name: String, in code: String) throws -> [String: String] {
        try typeLetProperties(named: name, in: code)
    }

    private static func typeLetProperties(named name: String, in code: String) throws -> [String: String] {
        let header = try NSRegularExpression(pattern: #"\b(?:class|struct|actor)\s+\#(name)\b"#)
        let propRx = try NSRegularExpression(pattern: #"^\s*(?:(?:package|internal)\s+)?let\s+(\w+)\s*:\s*([A-Z]\w*)\b"#)
        var result: [String: String] = [:]
        var inTarget = false
        var depth = 0
        for line in code.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if !inTarget, firstMatch(header, in: line) {
                inTarget = true
            }
            if inTarget, depth == 1, let pair = twoCaptures(propRx, in: line) {
                result[pair.0] = pair.1
            }
            if inTarget {
                depth += braceDelta(line)
                if depth == 0, line.contains("}") {
                    inTarget = false
                }
            }
        }
        return result
    }

    /// Every non-private optional closure hook declared on a coordinator:
    /// `struct Hooks { var <name>: (...) ? }`, direct `var <name>: (...) ?`,
    /// or closure parameters of `func wire(...)`.
    private static func declaredHooks(in sources: [String: String]) throws -> Set<String> {
        let patterns = try HookPatterns()
        var hooks: Set<String> = []
        for raw in sources.values {
            scanCoordinator(SwiftLexStripper.strip(raw), patterns: patterns, into: &hooks)
        }
        return hooks
    }

    private struct HookPatterns {
        let typeDecl: NSRegularExpression
        let optClosure: NSRegularExpression
        let wireParam: NSRegularExpression

        init() throws {
            typeDecl = try NSRegularExpression(
                pattern: #"^\s*(?:[\w@()]+\s+)*(?:class|struct|actor)\s+([A-Z]\w*)\b"#
            )
            optClosure = try NSRegularExpression(
                pattern: #"^\s*(?:(?:package|internal)\s+)?var\s+(\w+)\s*:\s*\(.*->.*\)\?"#
            )
            wireParam = try NSRegularExpression(
                pattern: #"\b(\w+)\s*:\s*(?:@escaping\s+)?(?:@MainActor\s+)?\([^()]*\)\s*(?:async\s+)?(?:throws\s+)?->"#
            )
        }
    }

    private static func scanCoordinator(_ stripped: String, patterns: HookPatterns, into hooks: inout Set<String>) {
        var owner: String?
        var depth = 0
        var hooksDepth: Int?
        var inWireHeader = false
        for line in stripped.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if depth == 0, let name = firstCapture(patterns.typeDecl, in: line) {
                owner = name
            }
            if line.contains("struct Hooks") {
                hooksDepth = depth + 1
            }
            inWireHeader = inWireHeader || (line.contains("func wire(") && !line.contains("inout Hooks"))
            if inWireHeader {
                collectWireParams(line, owner: owner, regex: patterns.wireParam, into: &hooks)
                if line.contains("{") {
                    inWireHeader = false
                }
            }
            collectPropertyHook(line, owner: owner, inScope: depth == 1 || depth == hooksDepth, regex: patterns.optClosure, into: &hooks)
            depth += braceDelta(line)
            if let target = hooksDepth, depth < target {
                hooksDepth = nil
            }
            if depth == 0 {
                owner = nil
            }
        }
    }

    private static func collectWireParams(
        _ line: String,
        owner: String?,
        regex: NSRegularExpression,
        into hooks: inout Set<String>
    ) {
        guard let owner else { return }
        for param in allCaptures(regex, in: line) {
            hooks.insert("\(owner).\(param)")
        }
    }

    private static func collectPropertyHook(
        _ line: String,
        owner: String?,
        inScope: Bool,
        regex: NSRegularExpression,
        into hooks: inout Set<String>
    ) {
        guard inScope,
              let owner,
              line.range(of: #"\b(?:private|fileprivate)\b"#, options: .regularExpression) == nil else { return }
        if let name = firstCapture(regex, in: line) {
            hooks.insert("\(owner).\(name)")
        }
    }

    /// Per-owner hook assignments in `AppContainerCoordinatorWiring.swift`:
    /// `c.<path>.wire { hooks in hooks.<name> = ... }`,
    /// `c.<path>.wire(<label>: { ... })`, and `c.<path>.<name> = ...`.
    private static func wiredHooks(in code: String, owners: [String: String]) throws -> Set<String> {
        let blockRx = try NSRegularExpression(pattern: #"\bc\.([\w.]+)\.wire\s*\{\s*(\w+)\s+in\b"#)
        let callRx = try NSRegularExpression(pattern: #"\bc\.([\w.]+)\.wire\s*\("#)
        let directRx = try NSRegularExpression(pattern: #"\bc\.([\w.]+)\.(\w+)\s*="#)
        let labelRx = try NSRegularExpression(pattern: #"\b(\w+)\s*:\s*\{"#)
        var wired: Set<String> = []
        var depth = 0
        var activeBlock: (owner: String, param: String, startDepth: Int)?
        var activeCallOwner: String?
        var callParenDepth = 0

        for line in code.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if let pair = twoCaptures(blockRx, in: line), let owner = owners[pair.0] {
                activeBlock = (owner, pair.1, depth + 1)
            } else if let path = firstCapture(callRx, in: line), let owner = owners[path] {
                activeCallOwner = owner
                callParenDepth = 0
            } else if let pair = twoCaptures(directRx, in: line), let owner = owners[pair.0] {
                wired.insert("\(owner).\(pair.1)")
            }
            if let block = activeBlock {
                let hookRx = try NSRegularExpression(pattern: #"\b\#(block.param)\.(\w+)\s*="#)
                for name in allCaptures(hookRx, in: line) {
                    wired.insert("\(block.owner).\(name)")
                }
            }
            if let callOwner = activeCallOwner {
                for label in allCaptures(labelRx, in: line) {
                    wired.insert("\(callOwner).\(label)")
                }
                callParenDepth += line.count { $0 == "(" } - line.count { $0 == ")" }
                if callParenDepth <= 0 {
                    activeCallOwner = nil
                }
            }
            depth += braceDelta(line)
            if let block = activeBlock, depth < block.startDepth {
                activeBlock = nil
            }
        }
        return wired
    }

    private static func braceDelta(_ line: String) -> Int {
        line.count { $0 == "{" } - line.count { $0 == "}" }
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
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

    private static func allCaptures(_ regex: NSRegularExpression, in text: String) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }
}
