// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Nothing is there for a test alone, or wired for nobody.
///
/// - Under `Sources/DishEngine/Coordinators` and `Sources/DishEngine/UIState`
///   every non-private function, and every non-private property of a class,
///   is used from `Sources` through a receiver of its own type, or says
///   `ForTesting` in its name.
/// - Every action a view is handed (a field of a `...Actions` struct under
///   `Sources/Dish` or `Sources/DishTV`) is invoked by a view.
/// - Every type declared under `Sources` is named by the app outside its own
///   declaration and extensions.
///
/// The name alone is not a use: `hub.rename()` does not call
/// `PairingCoordinator.rename()`, and filling a field is not invoking it.
final class ReachabilityTests: XCTestCase {

    private static let scopes = ["Sources/DishEngine/Coordinators", "Sources/DishEngine/UIState"]
    private static let viewScopes = ["Sources/Dish", "Sources/DishTV"]

    /// A tree of its own for the rule: one coordinator, another type with a
    /// function of the same name, and a page that uses both.
    private static let sample = [
        "Sources/DishEngine/Coordinators/Alpha.swift": """
        final class Alpha {
            struct Hooks {
                var onMoved: (() -> Void)?
            }
            private var hidden = 0
            var orphan: Int { 0 }
            var read: Int { 0 }
            var stateForTesting: Int { hidden }
            func rename() {}
            func used() { helper() }
            func helper() {}
            func viaAlias() {}
            func viaProtocol() {}
            func onNextLine() {}
        }
        extension Alpha: Renaming {}
        func freeUsed() {}
        func freeOrphan() {}
        """,
        "Sources/Dish/PageActions.swift": """
        struct PageActions {
            let open: () -> Void
            var filledOnly: () -> Void = {}
            var sheets = SheetActions()
            static let preview = PageActions(open: {})
        }
        struct SheetActions {
            var close: () -> Void = {}
            var orphan: () -> Void = {}
        }
        func makeActions(_ result: inout PageActions) {
            result.filledOnly = {}
        }
        """,
        "Sources/DishEngine/Network/Hub.swift": """
        final class Hub {
            func rename() {}
        }
        protocol Renaming {
            func viaProtocol()
        }
        struct Roots {
            let alpha: Alpha
        }
        """,
        "Sources/Dish/Page.swift": """
        struct Page {
            let alpha: Alpha
            let hub: Hub
            let renaming: any Renaming
            let roots: Roots
            let actions: PageActions
            func draw() {
                actions.open()
                actions.sheets.close()
                hub.rename()
                alpha.used()
                _ = alpha.read
                renaming.viaProtocol()
                let later = { [weak moved = roots.alpha] in moved?.viaAlias() }
                roots.alpha
                    .onNextLine()
                freeUsed()
            }
        }
        """
    ]

    /// Types the app never names, found when the rule was written (2026-12-30).
    /// Each is kept by its tests alone or by nothing, and each needs a
    /// decision of its own: use it, or delete it with its tests. The record
    /// may only shrink.
    private static let recordedUnnamedTypes: Set = [
        "AudioChannelRemap",
        "ControllerVirtualMouse",
        "EmptyPcCardView",
        "MicMute",
        "MoonlightControlSealer",
        "MoonlightMouseButton",
        "PunktfunkDiscovery",
        "PunktfunkTransportAdapter",
        "ScreenTelemetryMetadataBox",
        "TVControllerChordMachine",
        "TVSiriRemoteCursorTracker",
        "TetheredStickState",
        "ToolbarLinkState"
    ]

    private static let generatedSources: Set = ["Sources/DishTokens/DishTokens.swift"]

    /// The types declared in `sources` that nothing in `sources` or `callers`
    /// names except their own declaration and their extensions.
    private static func unnamedTypes(in sources: [String: String], callers: [String] = []) throws -> Set<String> {
        let declaration = try NSRegularExpression(pattern: #"\b(?:class|struct|enum|actor|protocol)\s+([A-Z]\w*)\b"#)
        let ownMention = try NSRegularExpression(pattern: #"\b(?:class|struct|enum|actor|protocol|extension)\s+([A-Z]\w*)\b"#)
        let word = try NSRegularExpression(pattern: #"\b[A-Z]\w*\b"#)
        func names(_ regex: NSRegularExpression, group: Int, in code: String) -> [String] {
            regex.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap { match in
                Range(match.range(at: group), in: code).map { String(code[$0]) }
            }
        }
        var declared: Set<String> = []
        var named: [String: Int] = [:]
        for (path, text) in sources {
            let code = SwiftLexStripper.strip(text)
            if !generatedSources.contains(path) {
                declared.formUnion(names(declaration, group: 1, in: code))
            }
            names(word, group: 0, in: code).forEach { named[$0, default: 0] += 1 }
            names(ownMention, group: 1, in: code).forEach { named[$0, default: 0] -= 1 }
        }
        for text in callers {
            names(word, group: 0, in: SwiftLexStripper.strip(text)).forEach { named[$0, default: 0] += 1 }
        }
        return declared.filter { named[$0, default: 0] <= 0 }
    }

    func testEveryTypeIsNamedByTheAppOutsideItsOwnDeclaration() throws {
        let callers = try ["App/Sources", "AppTV/Sources", "AppTV/TopShelf"].flatMap(RepoFiles.swiftFiles(under:)).map(RepoFiles.read)
        XCTAssertFalse(callers.isEmpty, "the scan must read the two apps")
        let unnamed = try Self.unnamedTypes(in: Self.repoSources(), callers: callers)
        XCTAssertEqual(
            unnamed.subtracting(Self.recordedUnnamedTypes).sorted(),
            [],
            "a type the app never names is kept by its tests alone, or by nothing: use it or delete it with them"
        )
        XCTAssertEqual(Self.recordedUnnamedTypes.subtracting(unnamed).sorted(), [], "take a type that is used or gone out of the record")
    }

    func testATypeIsNamedByAUseNotByItsOwnExtension() throws {
        let sample = [
            "Sources/A.swift": """
            struct Used {}
            final class OnlyExtended {}
            extension OnlyExtended: Sendable {}
            enum Orphan { case one }
            protocol NamedInAComment {}
            // NamedInAComment is only mentioned here
            let value = Used()
            """
        ]
        XCTAssertEqual(try Self.unnamedTypes(in: sample).sorted(), ["NamedInAComment", "OnlyExtended", "Orphan"])
        XCTAssertEqual(try Self.unnamedTypes(in: sample, callers: ["let x: Orphan = .one"]).sorted(), ["NamedInAComment", "OnlyExtended"])
    }

    private static func repoSources() throws -> [String: String] {
        try Dictionary(uniqueKeysWithValues: RepoFiles.swiftFiles(under: "Sources").map { try ($0, RepoFiles.read($0)) })
    }

    func testEveryCoordinatorAndStoreMemberIsUsedThroughAReceiverOfItsOwnType() throws {
        let index = try SourceIndex(scopes: Self.scopes, sources: Self.repoSources())
        XCTAssertGreaterThan(index.members.count, 400, "the scan must find the coordinators' and the stores' members")
        let unused = index.members.filter { !index.isUsed($0) }.map(\.description)
        XCTAssertEqual(unused, [], "delete it, call it from the app, or name it ...ForTesting when a test must read it")
    }

    /// The rule on a tree of its own: a call on another type's receiver, a
    /// test-only probe and a member nothing names are told apart.
    func testAUseIsACallThroughAReceiverOfTheMembersOwnType() throws {
        let index = try SourceIndex(scopes: ["Sources/DishEngine/Coordinators"], sources: Self.sample)
        XCTAssertEqual(
            index.members.map(\.name).sorted(),
            [
                "freeOrphan", "freeUsed", "helper", "onNextLine", "orphan", "read", "rename",
                "stateForTesting", "used", "viaAlias", "viaProtocol"
            ],
            "private members and a value type's fields are not in the rule"
        )
        let unused = index.members.filter { !index.isUsed($0) }.map(\.name).sorted()
        XCTAssertEqual(unused, ["freeOrphan", "orphan", "rename"])
    }

    func testEveryActionAViewIsHandedIsInvokedByAView() throws {
        let index = try SourceIndex(scopes: Self.viewScopes, sources: Self.repoSources(), holding: .fieldsOfTypes(suffix: "Actions"))
        XCTAssertGreaterThan(index.members.count, 120, "the scan must find the pages' actions")
        let unused = index.members.filter { !index.isUsed($0) }.map(\.description)
        XCTAssertEqual(unused, [], "an action no view invokes goes, with the engine path only it reached")
    }

    func testFillingAnActionIsNotInvokingIt() throws {
        let index = try SourceIndex(scopes: ["Sources/Dish"], sources: Self.sample, holding: .fieldsOfTypes(suffix: "Actions"))
        XCTAssertEqual(index.members.map(\.name).sorted(), ["close", "filledOnly", "open", "orphan", "sheets"])
        let unused = index.members.filter { !index.isUsed($0) }.map(\.name).sorted()
        XCTAssertEqual(unused, ["filledOnly", "orphan"])
    }
}

/// A non-private function or class property, with where it is declared.
struct EngineMember: CustomStringConvertible {
    let owner: String?
    let name: String
    let file: String
    let line: Int

    var description: String {
        "\(file):\(line): \(owner.map { "\($0)." } ?? "")\(name)"
    }
}

/// The sources as the reachability rules read them: what the files under
/// `scopes` declare, and which type each name is bound to where it is used
/// as a receiver.
struct SourceIndex {

    /// Which declarations a rule holds to a use.
    enum Holding {
        /// Non-private functions, and the non-private properties of classes;
        /// what a type uses of its own counts.
        case functionsAndClassProperties
        /// The stored fields of the types named with `suffix`; only a read
        /// or a call through a receiver counts.
        case fieldsOfTypes(suffix: String)
    }

    private struct OpenType {
        let name: String
        let memberDepth: Int
        let isPrivate: Bool
    }

    private struct Patterns {
        let header: NSRegularExpression
        let function: NSRegularExpression
        let property: NSRegularExpression
        let privacy: NSRegularExpression
        let typeName: NSRegularExpression
        let typed: NSRegularExpression
        let injected: NSRegularExpression
        let made: NSRegularExpression
        let alias: NSRegularExpression
        let access: NSRegularExpression
        let declared: NSRegularExpression
        let mention: NSRegularExpression

        init() throws {
            let modifiers = #"((?:(?:[a-z]+(?:\(set\))?|@\w+(?:\([^)]*\))?)\s+)*)"#
            let type = #"(class|actor|struct|enum|protocol|extension)\s+([A-Z]\w*)\b([^{]*)\{"#
            header = try NSRegularExpression(pattern: #"^\s*"# + modifiers + type)
            function = try NSRegularExpression(pattern: #"^\s*"# + modifiers + #"func\s+(\w+)"#)
            property = try NSRegularExpression(pattern: #"^\s*"# + modifiers + #"(?:var|let)\s+(\w+)"#)
            privacy = try NSRegularExpression(pattern: #"\b(?:private|fileprivate)\b(?!\()"#)
            typeName = try NSRegularExpression(pattern: #"[A-Z]\w*"#)
            typed = try NSRegularExpression(pattern: #"\b(\w+)\s*:\s*(?:(?:any|some|inout)\s+)?([A-Z]\w*)"#)
            injected = try NSRegularExpression(pattern: #"@Environment\(\s*([A-Z]\w*)\.self\s*\)\s*(?:private\s+)?var\s+(\w+)"#)
            made = try NSRegularExpression(pattern: #"\b(?:let|var)\s+(\w+)\s*=\s*([A-Z]\w*)\s*\("#)
            alias = try NSRegularExpression(
                pattern: #"(?:\b(?:let|var)\s+|\[\s*(?:weak\s+|unowned\s+)?|,\s*(?:weak\s+|unowned\s+)?)"#
                    + #"(\w+)\s*=\s*[\w.?]*?(\w+)\??\s*(?=$|[\],{])"#,
                options: .anchorsMatchLines
            )
            access = try NSRegularExpression(pattern: #"(?<!\w)(\w+)\??\.(?=(\w+)\b(?!\s*=[^=]))"#)
            declared = try NSRegularExpression(pattern: #"\b(?:func|var|let|case)\s+(\w+)\b"#)
            mention = try NSRegularExpression(pattern: #"(?:\bself\??\.|\bSelf\.|(?<![\w.]))(\w+)\b"#)
        }
    }

    private static let dot = UInt16(UInt8(ascii: "."))

    private(set) var members: [EngineMember] = []
    private let holding: Holding
    private var properties: Set<String> = []
    private var statics: Set<String> = []
    private var referenceTypes: Set<String> = []
    private var bodies: [String: [String]] = [:]
    private var adopters: [String: Set<String>] = [:]
    private var global: [String: Set<String>] = [:]
    private var local: [String: [String: Set<String>]] = [:]
    private var reached: Set<String> = []
    private var mentioned: [String: Set<String>] = [:]
    private var freeMentions: Set<String> = []

    init(scopes: [String], sources: [String: String], holding: Holding = .functionsAndClassProperties) throws {
        self.holding = holding
        let patterns = try Patterns()
        let stripped = sources.mapValues(SwiftLexStripper.strip)
        let continuation = try NSRegularExpression(pattern: #"\n\s*(?=\.)"#)
        let flat = stripped.mapValues { text in
            continuation.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        for file in stripped.keys.sorted() {
            let lines = (stripped[file] ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let inScope = scopes.contains { file.hasPrefix($0 + "/") }
            scanDeclarations(in: file, lines: lines, collecting: inScope, patterns)
        }
        let held = members.filter { isHeld($0) }
        members = held
        bindNames(in: flat, patterns)
        try collectUses(in: flat, patterns)
    }

    func isUsed(_ member: EngineMember) -> Bool {
        guard let owner = member.owner else {
            return freeMentions.contains(member.name)
        }
        let throughReceiver = reached.contains("\(owner).\(member.name)")
        switch holding {
        case .functionsAndClassProperties:
            return member.name.hasSuffix("ForTesting") || throughReceiver || (mentioned[owner]?.contains(member.name) ?? false)
        case .fieldsOfTypes:
            return throughReceiver
        }
    }

    private func isHeld(_ member: EngineMember) -> Bool {
        let isProperty = properties.contains(member.description)
        switch holding {
        case .functionsAndClassProperties:
            return !isProperty || (member.owner.map(referenceTypes.contains) ?? false)
        case let .fieldsOfTypes(suffix):
            return isProperty && !statics.contains(member.description) && (member.owner?.hasSuffix(suffix) ?? false)
        }
    }

    // MARK: - Declarations

    private mutating func scanDeclarations(in file: String, lines: [String], collecting: Bool, _ patterns: Patterns) {
        var open: [OpenType] = []
        var depth = 0
        for (offset, line) in lines.enumerated() {
            let enclosing = open.last
            if let enclosing {
                bodies[enclosing.name, default: []].append(line)
            }
            let header = Self.groups(patterns.header, in: line)
            if collecting, header == nil {
                let function = Self.groups(patterns.function, in: line)
                let found = function ?? Self.groups(patterns.property, in: line)
                let atMemberDepth = enclosing.map { depth == $0.memberDepth } ?? (depth == 0 && function != nil)
                let hidden = found.map { ViewSweep.matches(patterns.privacy, $0[0]) } ?? true
                if let found, atMemberDepth, !hidden, !(enclosing?.isPrivate ?? false) {
                    let member = EngineMember(owner: enclosing?.name, name: found[1], file: file, line: offset + 1)
                    members.append(member)
                    if function == nil {
                        properties.insert(member.description)
                    }
                    if found[0].contains("static ") {
                        statics.insert(member.description)
                    }
                }
            }
            if let header {
                openType(header, memberDepth: depth + 1, onto: &open, patterns)
            }
            depth += line.count { $0 == "{" } - line.count { $0 == "}" }
            while let last = open.last, depth < last.memberDepth {
                open.removeLast()
            }
        }
    }

    private mutating func openType(_ header: [String], memberDepth: Int, onto open: inout [OpenType], _ patterns: Patterns) {
        let (modifiers, kind, name, inherits) = (header[0], header[1], header[2], header[3])
        if kind == "class" || kind == "actor" {
            referenceTypes.insert(name)
        }
        let clause = inherits.components(separatedBy: " where ").first ?? inherits
        for adopted in ViewSweep.captures(patterns.typeName, group: 0, in: clause) {
            adopters[adopted, default: []].insert(name)
        }
        let isPrivateExtension = kind == "extension" && ViewSweep.matches(patterns.privacy, modifiers)
        open.append(OpenType(name: name, memberDepth: memberDepth, isPrivate: isPrivateExtension))
    }

    // MARK: - Names

    private mutating func bindNames(in flat: [String: String], _ patterns: Patterns) {
        for (file, text) in flat {
            for match in Self.allGroups(patterns.typed, in: text) + Self.allGroups(patterns.made, in: text) {
                bind(match[0], to: [match[1]], in: file)
            }
            for match in Self.allGroups(patterns.injected, in: text) {
                bind(match[1], to: [match[0]], in: file)
            }
        }
        for _ in 0 ..< 2 {
            for (file, text) in flat {
                for match in Self.allGroups(patterns.alias, in: text) {
                    bind(match[0], to: global[match[1]] ?? [], in: file)
                }
            }
        }
    }

    private mutating func bind(_ name: String, to types: Set<String>, in file: String) {
        guard !types.isEmpty else { return }
        global[name, default: []].formUnion(types)
        local[file, default: [:]][name, default: []].formUnion(types)
    }

    // MARK: - Uses

    private mutating func collectUses(in flat: [String: String], _ patterns: Patterns) throws {
        let names = Set(members.map(\.name))
        let owners = Set(members.compactMap(\.owner))
        let free = members.filter { $0.owner == nil }.map(\.name)
        let freeCall = try NSRegularExpression(pattern: #"(?<![\w.])(?<!func )("# + free.joined(separator: "|") + #")\b"#)
        for (file, text) in flat {
            let unicode = text as NSString
            for match in patterns.access.matches(in: text, range: NSRange(location: 0, length: unicode.length)) {
                let name = unicode.substring(with: match.range(at: 2))
                guard names.contains(name) else { continue }
                let receiver = unicode.substring(with: match.range(at: 1))
                let start = match.range(at: 1).location
                let chained = start > 0 && unicode.character(at: start - 1) == Self.dot
                let bound = chained ? global[receiver] ?? [] : local[file]?[receiver] ?? []
                for type in bound.union([receiver]) {
                    reached.insert("\(type).\(name)")
                    for adopter in adopters[type] ?? [] {
                        reached.insert("\(adopter).\(name)")
                    }
                }
            }
            if !free.isEmpty {
                freeMentions.formUnion(ViewSweep.captures(freeCall, group: 1, in: text))
            }
        }
        for owner in owners {
            mentioned[owner] = (bodies[owner] ?? []).reduce(into: Set<String>()) { $0.formUnion(Self.mentions(in: $1, patterns)) }
        }
    }

    /// The names a line uses unqualified or through `self`, its own declaration aside.
    private static func mentions(in line: String, _ patterns: Patterns) -> [String] {
        var found = ViewSweep.captures(patterns.mention, group: 1, in: line)
        let declared = ViewSweep.captures(patterns.declared, group: 1, in: line)
        for name in declared {
            if let index = found.firstIndex(of: name) {
                found.remove(at: index)
            }
        }
        return found
    }

    // MARK: - Matching

    /// The capture groups of the first match of `regex` in `text`, an unmatched group as "".
    private static func groups(_ regex: NSRegularExpression, in text: String) -> [String]? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1 ..< match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    private static func allGroups(_ regex: NSRegularExpression, in text: String) -> [[String]] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (1 ..< match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }
}
