// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Fail-closed source scanner backing `PrivacyKeyParityTests` (`X-18`).
enum PrivacyKeyScanner {
    struct ExtractionResult: Equatable {
        let keys: [String: [String]]
        let unresolved: [String]
    }

    enum ParityResult: Equatable {
        case ok
        case missingPrivacyDocument
        case unresolved([String])
        case undocumented([String])
    }

    struct KeySite {
        let expr: String
        let offset: Int
    }

    static let ignoredForKeyCallees: Set = [
        "encode", "encodeIfPresent", "encodeNil", "decode", "decodeIfPresent",
        "nestedContainer", "nestedUnkeyedContainer", "removeValue", "setObject", "localizedString"
    ]

    static let auditedGenericWrapperFiles: Set = [
        "Sources/DishEngine/Util/PersistedJsonStore.swift"
    ]

    static let auditedVolatileDomainFiles: Set = [
        "Sources/Dish/Scene/UITestEnvironment.swift",
        "Sources/DishTV/DishTVScene.swift"
    ]

    static func verify(extraction: ExtractionResult, privacyMarkdown: String?) -> ParityResult {
        guard let privacyMarkdown, !privacyMarkdown.isEmpty else {
            return .missingPrivacyDocument
        }
        if !extraction.unresolved.isEmpty {
            return .unresolved(extraction.unresolved.sorted())
        }
        let backticks = extractBacktickSpans(from: privacyMarkdown)
        let missing = extraction.keys.keys.filter { !isKeyDocumented($0, in: backticks) }.sorted()
        return missing.isEmpty ? .ok : .undocumented(missing)
    }

    static func extractFromRepository() throws -> ExtractionResult {
        var sources: [String: String] = [:]
        for path in RepoFiles.swiftFiles(under: "Sources") {
            sources[path] = try RepoFiles.read(path)
        }
        return try extract(from: sources)
    }

    static func extract(from files: [String: String]) throws -> ExtractionResult {
        let stripped = files.mapValues(stripCommentsPreservingStrings)
        let index = try SymbolIndex.build(from: stripped)
        var found: [String: Set<String>] = [:]
        var unresolved: [String] = []

        for (path, source) in stripped.sorted(by: { $0.key < $1.key }) {
            guard mentionsPersistence(source), !auditedGenericWrapperFiles.contains(path) else { continue }
            let loops = LoopBinding.scan(in: source)
            for site in scanKeySites(in: source) {
                let res = resolve(site: site, path: path, source: source, loops: loops, index: index)
                if res.exemptVolatile {
                    continue
                }
                if res.keys.isEmpty {
                    unresolved.append("\(path): \(site.expr)")
                } else {
                    for key in res.keys where !key.isEmpty {
                        found[key, default: []].insert(path)
                    }
                }
            }
        }
        return ExtractionResult(keys: found.mapValues { $0.sorted() }, unresolved: unresolved)
    }

    private static func mentionsPersistence(_ source: String) -> Bool {
        source.contains("UserDefaults") || source.contains("@AppStorage") || source.contains("PersistedJsonStore")
    }

    private static func isKeyDocumented(_ key: String, in backticks: Set<String>) -> Bool {
        if backticks.contains(key) {
            return true
        }
        return key.hasSuffix(":") && backticks.contains { $0.hasPrefix(key) && $0.count > key.count }
    }

    private static func extractBacktickSpans(from markdown: String) -> Set<String> {
        guard let regex = try? NSRegularExpression(pattern: #"`([^`\r\n]+)`"#) else { return [] }
        return Set(captures(regex, group: 1, in: markdown))
    }
}

// MARK: - Symbol Indexing & Resolution

private extension PrivacyKeyScanner {
    struct Resolution {
        let keys: [String]
        let exemptVolatile: Bool
    }

    struct FileSymbols {
        var values: [String: [String]] = [:]
        var functions: [String: [String]] = [:]
    }

    struct SymbolIndex {
        let byFile: [String: FileSymbols]
        let qualifiedValues: [String: [String]]
        let qualifiedFunctions: [String: [String]]

        static func build(from stripped: [String: String]) throws -> SymbolIndex {
            let typeRegex = try NSRegularExpression(pattern: #"\b(?:struct|class|enum|actor)\s+([A-Z][A-Za-z0-9_]*)\b"#)
            let bindRegex = try NSRegularExpression(pattern: #"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::[^=\{\n]+)?=\s*"#)
            let computedRegex = try NSRegularExpression(pattern: #"\bvar\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*String\s*\{"#)
            let funcRegex = try NSRegularExpression(pattern: #"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*\([^)]*\)\s*->\s*String\s*\{"#)
            var byFile: [String: FileSymbols] = [:]
            var qValues: [String: [String]] = [:]
            var qFuncs: [String: [String]] = [:]

            for (path, source) in stripped {
                let types = PrivacyKeyScanner.captures(typeRegex, group: 1, in: source)
                let symbols = scanFileSymbols(source, bind: bindRegex, computed: computedRegex, fn: funcRegex)
                byFile[path] = symbols
                for typeName in types {
                    for (name, vals) in symbols.values {
                        qValues["\(typeName).\(name)"] = vals
                    }
                    for (name, vals) in symbols.functions {
                        qFuncs["\(typeName).\(name)"] = vals
                    }
                }
            }
            return SymbolIndex(byFile: byFile, qualifiedValues: qValues, qualifiedFunctions: qFuncs)
        }

        private static func scanFileSymbols(
            _ source: String,
            bind: NSRegularExpression,
            computed: NSRegularExpression,
            fn: NSRegularExpression
        ) -> FileSymbols {
            let chars = Array(source)
            var scalars = scanBindings(source, chars: chars, regex: bind)
            scanComputed(source, chars: chars, regex: computed, into: &scalars)
            let funcs = scanFunctions(source, chars: chars, regex: fn, scalars: scalars)
            return FileSymbols(values: scalars, functions: funcs)
        }

        private static func scanBindings(_ source: String, chars: [Character], regex: NSRegularExpression) -> [String: [String]] {
            var scalars: [String: [String]] = [:]
            var collections: [(String, String)] = []
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let nameRange = Range(match.range(at: 1), in: source),
                      let fullRange = Range(match.range, in: source) else { continue }
                let name = String(source[nameRange])
                let idx = source.distance(from: source.startIndex, to: fullRange.upperBound)
                guard idx < chars.count else { continue }
                if chars[idx] == "\"" {
                    let (lit, _) = PrivacyKeyScanner.readStringLiteralOrPrefix(chars, from: idx + 1)
                    if !lit.isEmpty {
                        scalars[name] = [lit]
                    }
                } else if chars[idx] == "[", let blk = PrivacyKeyScanner.readBalancedBlock(chars, open: "[", close: "]", from: idx) {
                    collections.append((name, blk))
                }
            }
            for (name, block) in collections {
                var items = PrivacyKeyScanner.extractStringLiteralsAndPrefixes(from: block)
                for ident in PrivacyKeyScanner.simpleIdentifiers(in: block) {
                    items.append(contentsOf: scalars[ident] ?? [])
                }
                if !items.isEmpty {
                    scalars[name] = Array(Set(items)).sorted()
                }
            }
            return scalars
        }

        private static func scanComputed(
            _ source: String,
            chars: [Character],
            regex: NSRegularExpression,
            into scalars: inout [String: [String]]
        ) {
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let nameRange = Range(match.range(at: 1), in: source),
                      let fullRange = Range(match.range, in: source) else { continue }
                let brace = source.distance(from: source.startIndex, to: fullRange.upperBound) - 1
                if let body = PrivacyKeyScanner.readBalancedBlock(chars, open: "{", close: "}", from: brace) {
                    let vals = PrivacyKeyScanner.extractStringLiteralsAndPrefixes(from: body)
                    if !vals.isEmpty {
                        scalars[String(source[nameRange])] = vals
                    }
                }
            }
        }

        private static func scanFunctions(
            _ source: String,
            chars: [Character],
            regex: NSRegularExpression,
            scalars: [String: [String]]
        ) -> [String: [String]] {
            var funcs: [String: [String]] = [:]
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let nameRange = Range(match.range(at: 1), in: source),
                      let fullRange = Range(match.range, in: source) else { continue }
                let brace = source.distance(from: source.startIndex, to: fullRange.upperBound) - 1
                if let body = PrivacyKeyScanner.readBalancedBlock(chars, open: "{", close: "}", from: brace) {
                    var vals = PrivacyKeyScanner.extractStringLiteralsAndPrefixes(from: body)
                    for ident in PrivacyKeyScanner.simpleIdentifiers(in: body) {
                        vals.append(contentsOf: scalars[ident] ?? [])
                    }
                    if !vals.isEmpty {
                        funcs[String(source[nameRange])] = Array(Set(vals)).sorted()
                    }
                }
            }
            return funcs
        }
    }

    struct LoopBinding {
        let vars: Set<String>
        let collection: String
        let bodyRange: Range<Int>

        static func scan(in source: String) -> [LoopBinding] {
            guard let regex = try? NSRegularExpression(pattern: #"\bfor\s+(\([^)]+\)|[A-Za-z_][A-Za-z0-9_]*)\s+in\s+([^\{\n]+)\{"#) else {
                return []
            }
            let chars = Array(source)
            var out: [LoopBinding] = []
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let varRange = Range(match.range(at: 1), in: source),
                      let collRange = Range(match.range(at: 2), in: source),
                      let fullRange = Range(match.range, in: source) else { continue }
                let vars = Set(PrivacyKeyScanner.simpleIdentifiers(in: String(source[varRange])).filter { $0 != "_" })
                let rawColl = String(source[collRange]).components(separatedBy: " where ").first ?? String(source[collRange])
                let brace = source.distance(from: source.startIndex, to: fullRange.upperBound) - 1
                if let endIdx = PrivacyKeyScanner.findMatchingClose(chars, open: "{", close: "}", from: brace) {
                    out.append(LoopBinding(
                        vars: vars,
                        collection: rawColl.trimmingCharacters(in: .whitespaces),
                        bodyRange: brace ..< endIdx
                    ))
                }
            }
            return out
        }
    }

    static func resolve(
        site: KeySite,
        path: String,
        source: String,
        loops: [LoopBinding],
        index: SymbolIndex
    ) -> Resolution {
        let expr = normalizeDotWhitespace(site.expr)
        let local = index.byFile[path] ?? FileSymbols()
        let direct = resolveExpression(expr, local: local, index: index)
        if !direct.isEmpty {
            return Resolution(keys: direct, exemptVolatile: false)
        }
        if let loopRes = resolveViaLoop(
            ident: expr,
            offset: site.offset,
            path: path,
            source: source,
            loops: loops,
            local: local,
            index: index
        ) {
            return loopRes
        }
        let wrapperKeys = resolveWrapperParameter(ident: expr, offset: site.offset, path: path, source: source, index: index)
        return Resolution(keys: wrapperKeys, exemptVolatile: false)
    }

    static func resolveViaLoop(
        ident: String,
        offset: Int,
        path: String,
        source: String,
        loops: [LoopBinding],
        local: FileSymbols,
        index: SymbolIndex
    ) -> Resolution? {
        for loop in loops where loop.vars.contains(ident) && loop.bodyRange.contains(offset) {
            let coll = normalizeDotWhitespace(loop.collection)
            if isVolatileDomainLoop(path: path, collection: coll, source: source) {
                return Resolution(keys: [], exemptVolatile: true)
            }
            let keys = resolveExpression(coll, local: local, index: index)
            if !keys.isEmpty {
                return Resolution(keys: keys, exemptVolatile: false)
            }
        }
        return nil
    }

    static func isVolatileDomainLoop(path: String, collection: String, source: String) -> Bool {
        guard auditedVolatileDomainFiles.contains(path) else { return false }
        return collection.contains("volatileDomain")
            || (source.contains("let \(collection) =") && source.contains("volatileDomain"))
    }

    static func resolveWrapperParameter(
        ident: String,
        offset: Int,
        path: String,
        source: String,
        index: SymbolIndex
    ) -> [String] {
        guard isSimpleIdentifier(ident), let fn = enclosingFunctionName(before: offset, param: ident, in: source) else {
            return []
        }
        let pattern = #"\b\#(NSRegularExpression.escapedPattern(for: fn))\s*\(([^)]*)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let local = index.byFile[path] ?? FileSymbols()
        var out: [String] = []
        for argList in captures(regex, group: 1, in: source) {
            for labelExpr in extractLabeledArg(label: ident, in: argList) {
                out.append(contentsOf: resolveExpression(normalizeDotWhitespace(labelExpr), local: local, index: index))
            }
        }
        return out
    }

    static func resolveExpression(_ expr: String, local: FileSymbols, index: SymbolIndex) -> [String] {
        if let callee = callTargetName(in: expr) {
            let fnHits = lookupFunction(callee, local: local, index: index)
            if !fnHits.isEmpty {
                return fnHits
            }
        }
        let literals = extractStringLiteralsAndPrefixes(from: expr)
        if !literals.isEmpty {
            return literals
        }
        var hits: [String] = []
        for (typeName, member) in qualifiedMembers(in: expr) {
            let vals = typeName == "Self" ? local.values[member] : index.qualifiedValues["\(typeName).\(member)"]
            hits.append(contentsOf: vals ?? [])
        }
        if !hits.isEmpty {
            return hits
        }
        for ident in simpleIdentifiers(in: expr) {
            hits.append(contentsOf: local.values[ident] ?? [])
        }
        return hits
    }

    static func lookupFunction(_ callee: String, local: FileSymbols, index: SymbolIndex) -> [String] {
        if let dot = callee.lastIndex(of: ".") {
            let prefix = String(callee[..<dot])
            let name = String(callee[callee.index(after: dot)...])
            return prefix == "Self" ? (local.functions[name] ?? []) : (index.qualifiedFunctions["\(prefix).\(name)"] ?? [])
        }
        return local.functions[callee] ?? []
    }
}
