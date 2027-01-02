// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The decisions a file makes on what a store tells it (V9), whatever the
/// fact is called there: the store's own member, a local bound to one or to
/// what a store's function returned, a local bound to a part of such a local,
/// an element of a fact's list, and a parameter or a property typed as one of
/// the engine's read models. A name lives as long as the braces it was
/// declared for, and a later declaration of the same name hides it.
///
/// A decision is a fact in an `if`, `guard`, `while`, `switch` or `where`
/// condition, a ternary or a comparison on one, and a collection lookup.
/// What a store's function answers is the engine's decision and passes; a
/// part read off that answer is a fact like any other.
enum FactUseSweep {

    struct Decision: Equatable, CustomStringConvertible {
        let line: Int
        let name: String

        var description: String {
            "\(line): \(name)"
        }
    }

    /// What happened, and not what is: the shell answers it once and lets it go.
    private static let events: Set = ["ScreenEventEnvelope"]

    /// The engine's read models: structs and enums named `...Fact` or
    /// `...Facts`, plus every struct or enum of ours a store's fact is typed as.
    struct ReadModels {
        let structs: Set<String>
        let enums: Set<String>

        var all: Set<String> {
            structs.union(enums)
        }
    }

    static func readModels() throws -> ReadModels {
        let structDecl = try NSRegularExpression(pattern: #"\bstruct\s+(\w+)\b"#)
        let enumDecl = try NSRegularExpression(pattern: #"\benum\s+(\w+)\b"#)
        let files = ["Sources/DishEngine", "Sources/DishCore"].flatMap(RepoFiles.swiftFiles(under:))
        var structs: Set<String> = []
        var enums: Set<String> = []
        for file in files {
            let code = try SwiftLexStripper.strip(RepoFiles.read(file))
            structs.formUnion(ViewSweep.captures(structDecl, group: 1, in: code))
            enums.formUnion(ViewSweep.captures(enumDecl, group: 1, in: code))
        }
        let fact = try NSRegularExpression(
            pattern: #"^\s*package\s+(?:private\(set\)\s+)?var\s+\w+\s*:\s*([^{=\n]+)"#,
            options: .anchorsMatchLines
        )
        let typeName = try NSRegularExpression(pattern: #"\b([A-Z]\w*)\b"#)
        let vended = try Set(RepoFiles.swiftFiles(under: "Sources/DishEngine/UIState").flatMap { file in
            try ViewSweep.captures(fact, group: 1, in: SwiftLexStripper.strip(RepoFiles.read(file)))
        }.flatMap { ViewSweep.captures(typeName, group: 1, in: $0) })
        let keep: (String) -> Bool = { $0.hasSuffix("Fact") || $0.hasSuffix("Facts") || vended.contains($0) }
        return ReadModels(
            structs: structs.filter(keep).subtracting(events),
            enums: enums.filter(keep).subtracting(events)
        )
    }

    static func decisions(
        in source: String,
        stores: Set<String>,
        factTypes: Set<String>,
        enumFactTypes: Set<String> = []
    ) throws -> [Decision] {
        var names = try FactNames(stores: stores, factTypes: factTypes, enumFactTypes: enumFactTypes)
        var uses: [String: FactUse] = [:]
        var found: [Decision] = []
        var inCondition = false
        let keyword = try NSRegularExpression(pattern: #"(?<![#\w])(if|guard|while|switch|where)\b"#)
        let lines = SwiftLexStripper.strip(source).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (index, line) in lines.enumerated() {
            let start = keyword.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)).flatMap { Range($0.range, in: line) }
            let condition = start.map { String(line[$0.lowerBound...]) } ?? (inCondition ? line : nil)
            for (name, kind) in names.visible {
                let use = try uses[name] ?? FactUse(of: name)
                uses[name] = use
                if use.decides(in: line, condition: condition, isValue: kind == .value) {
                    found.append(Decision(line: index + 1, name: name))
                }
            }
            try names.read(line)
            inCondition = condition != nil && !line.contains("{")
        }
        return found
    }
}

/// What it looks like when a line decides on `name`.
private struct FactUse {
    /// One step down from a held name, a call's arguments included.
    static let step = #"\??\.\w+(?:\([^()]*\))?"#
    private static let compared = #"(?:==|!=|<=|>=|<|>)"#
    private static let lookups = [
        "first", "last", "filter", "contains", "allSatisfy", "isEmpty", "count", "map", "compactMap", "flatMap", "reduce", "sorted",
        "min", "max", "firstIndex", "prefix", "suffix", "dropFirst", "dropLast", "enumerated", "reversed", "joined", "keys", "values"
    ].joined(separator: "|")

    private let partInCondition: NSRegularExpression
    private let partAnywhere: [NSRegularExpression]
    private let wholeInCondition: NSRegularExpression
    private let wholeAnywhere: [NSRegularExpression]

    init(of name: String) throws {
        let held = #"(?<![\w.])"# + name
        let part = held + "(?:" + Self.step + #")*\??\.\w+\b(?!\s*\()"#
        let whole = held + #"\b(?![\w:(]|\??\.)"#
        partInCondition = try NSRegularExpression(pattern: part)
        partAnywhere = try [
            part + #"[^,;{}()?]*\s\?\s"#,
            part + #"\s*"# + Self.compared + #"\s"#,
            Self.compared + #"\s"# + part,
            held + "(?:" + Self.step + #")*\??\.(?:"# + Self.lookups + #")\b"#
        ].map { try NSRegularExpression(pattern: $0) }
        wholeInCondition = try NSRegularExpression(pattern: whole)
        wholeAnywhere = try [
            held + #"\s\?\s"#,
            held + #"\s*"# + Self.compared + #"\s"#,
            Self.compared + #"\s"# + whole
        ].map { try NSRegularExpression(pattern: $0) }
    }

    func decides(in line: String, condition: String?, isValue: Bool) -> Bool {
        if let condition, ViewSweep.matches(partInCondition, condition) || (isValue && ViewSweep.matches(wholeInCondition, condition)) {
            return true
        }
        return (partAnywhere + (isValue ? wholeAnywhere : [])).contains { ViewSweep.matches($0, line) }
    }
}

/// The names that stand for a fact at a point of a file.
private struct FactNames {

    enum Kind {
        /// One of the six stores. Its members are facts; the store is not.
        case store
        /// A read model, or what a store's function answered.
        case fact
        /// What a fact's property holds, which may be a single value that
        /// decides by itself.
        case value
        /// Another thing of the same name.
        case other
    }

    private struct Binding {
        let name: String
        let kind: Kind
        let floor: Int
        /// A parameter and an `if let` end with the block that follows them;
        /// a local and a property end with the block they stand in.
        let endsWithItsBlock: Bool
        var entered = false
    }

    private let typed: NSRegularExpression?
    private let typedEnum: NSRegularExpression?
    private let typedOtherwise = #"(?<![\w.])([a-z_]\w*)\s*:\s*\[?\s*[A-Z]\w*\b(?![\w.(])"#
    private let assigned = #"\b(?:let|var)\s+(\w+)\s*(?:=|:)"#
    private let closureParameters = #"\{\s*(?:\[[^\]]*\]\s*)?\(?\s*(\w+(?:\s*,\s*\w+)*)\s*\)?\s+in\b"#
    private let property = #"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:[a-z]+(?:\(set\))?\s+)*(?:let|var)\s+\w+\s*:"#
    private let block = #"(?<![#\w])(?:if|while|case|for)\b"#
    private var compiled: [String: NSRegularExpression] = [:]
    private var bindings: [Binding]
    private var depth = 0

    init(stores: Set<String>, factTypes: Set<String>, enumFactTypes: Set<String>) throws {
        let structs = factTypes.sorted { $0.count > $1.count }.joined(separator: "|")
        typed = factTypes.isEmpty ? nil : try NSRegularExpression(
            pattern: #"(?<![\w.])([a-z_]\w*)\s*:\s*\[?\s*(?:"# + structs + #")\b(?![\w.(])"#
        )
        let enums = enumFactTypes.sorted { $0.count > $1.count }.joined(separator: "|")
        typedEnum = enumFactTypes.isEmpty ? nil : try NSRegularExpression(
            pattern: #"(?<![\w.])([a-z_]\w*)\s*:\s*\[?\s*(?:"# + enums + #")\b(?![\w.(])"#
        )
        bindings = stores.sorted().map { Binding(name: $0, kind: .store, floor: 0, endsWithItsBlock: false) }
    }

    var visible: [(name: String, kind: Kind)] {
        var latest: [String: Kind] = [:]
        for binding in bindings {
            latest[binding.name] = binding.kind
        }
        return latest.filter { $0.value != .other }.sorted { $0.key < $1.key }.map { (name: $0.key, kind: $0.value) }
    }

    mutating func read(_ line: String) throws {
        var bound: [String: Kind] = [:]
        for (name, kind) in visible {
            try bound.merge(facts(under: name, kind, in: line)) { first, _ in first }
        }
        let endsWithItsBlock = try ViewSweep.matches(regex(block), line) || !ViewSweep.matches(regex(assigned), line)
        for (name, kind) in bound.sorted(by: { $0.key < $1.key }) {
            bindings.append(Binding(name: name, kind: kind, floor: depth, endsWithItsBlock: endsWithItsBlock))
        }
        let isProperty = try ViewSweep.matches(regex(property), line)
        if let typed {
            for name in ViewSweep.captures(typed, group: 1, in: line) where bound[name] == nil {
                bound[name] = .fact
                bindings.append(Binding(name: name, kind: .fact, floor: depth, endsWithItsBlock: !isProperty))
            }
        }
        if let typedEnum {
            for name in ViewSweep.captures(typedEnum, group: 1, in: line) where bound[name] == nil {
                bound[name] = .value
                bindings.append(Binding(name: name, kind: .value, floor: depth, endsWithItsBlock: !isProperty))
            }
        }
        try hide(in: line, except: Set(bound.keys))
        walkBraces(of: line)
    }

    /// The names `line` gives to what is held under `name`.
    private mutating func facts(under name: String, _ kind: Kind, in line: String) throws -> [String: Kind] {
        let held = #"(?<![\w.])"# + name
        let end = #"(?=\s*(?:$|[{,]|else\b))"#
        let atLeast = kind == .store ? "+" : "*"
        let answer = try regex(#"\b(?:let|var)\s+(\w+)\s*=\s*"# + held + "(?:" + FactUse.step + ")" + atLeast + end)
        let part = try regex(#"\b(?:let|var)\s+(\w+)\s*=\s*"# + held + "(?:" + FactUse.step + #")*\??\.\w+"# + end)
        let element = try regex(#"\bForEach\(\s*"# + held + "(?:" + FactUse.step + #")*[^{}]*\{\s*(\w+)\s+in\b"#)
        let item = try regex(#"\bfor\s+(\w+)\s+in\s+"# + held + #"\b"#)
        var out: [String: Kind] = [:]
        for name in ViewSweep.captures(answer, group: 1, in: line) + ViewSweep.captures(element, group: 1, in: line) {
            out[name] = .fact
        }
        for name in ViewSweep.captures(item, group: 1, in: line) {
            out[name] = .fact
        }
        for name in ViewSweep.captures(part, group: 1, in: line) {
            out[name] = .value
        }
        return out
    }

    /// Another thing of a visible name: a local with a value or a type of its
    /// own, a parameter of another type, a closure's parameter.
    private mutating func hide(in line: String, except bound: Set<String>) throws {
        let names = Set(visible.filter { $0.kind != .store }.map(\.name)).subtracting(bound)
        let local = try names.intersection(ViewSweep.captures(regex(assigned), group: 1, in: line))
        let parameters = try ViewSweep.captures(regex(closureParameters), group: 1, in: line)
            .flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        let others = try names.intersection(ViewSweep.captures(regex(typedOtherwise), group: 1, in: line) + parameters).subtracting(local)
        let endsWithItsBlock = try ViewSweep.matches(regex(block), line)
        bindings += local.sorted().map { Binding(name: $0, kind: .other, floor: depth, endsWithItsBlock: endsWithItsBlock) }
        bindings += others.sorted().map { Binding(name: $0, kind: .other, floor: depth, endsWithItsBlock: true) }
    }

    private mutating func regex(_ pattern: String) throws -> NSRegularExpression {
        if let known = compiled[pattern] {
            return known
        }
        let made = try NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
        compiled[pattern] = made
        return made
    }

    private mutating func walkBraces(of line: String) {
        for character in line {
            if character == "{" {
                depth += 1
                for index in bindings.indices where bindings[index].endsWithItsBlock && depth > bindings[index].floor {
                    bindings[index].entered = true
                }
            } else if character == "}" {
                depth -= 1
                bindings.removeAll { binding in
                    binding.endsWithItsBlock ? binding.entered && depth <= binding.floor : depth < binding.floor
                }
            }
        }
    }
}
