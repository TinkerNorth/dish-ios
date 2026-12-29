// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Mechanically eliminates the SwiftLint extension-split god-class loophole
/// across `Sources/` via a comment- and string-stripped declaration scanner:
/// 1. Aggregate per-type LOC cap (`<= 750` stateful `class`/`actor`; `<= 1000` `struct`/`enum`).
/// 2. Max files per stateful type (`<= 2` non-RT; `<= 4` documented RT hot-path ceiling).
/// 3. Stored instance property cap (`<= 18` non-RT; `<= 25` RT hot-path).
/// 4. Cross-extension non-private mutable stored `var` cap (`<= 4` on multi-file classes).
/// 5. Domain-named files only (zero `+D<n>`, `+Round<n>`, `+Dish<n>`, `+Phase<n>`, `+StreamDomainSplit`).
final class TypeSizeAndEncapsulationTests: XCTestCase {

    /// SwiftLint-bounded (`file_length <= 500`) real-time hot-path classes (`ERR-R4-14`).
    private static let rtHotPathClasses: Set = [
        "SatelliteClient",
        "ScreenMediaClient",
        "MoonlightControlSession",
        "VideoToolboxDecoder",
        "ScreenAudioPlayer",
        "MediaReceiveRunner",
        "PadFeed",
        "PadRecord",
        "MoonlightMediaReceiver",
        "MoonlightVideoReassembler",
        "PictureMetalRenderer"
    ]

    /// Exempt generated/catalog namespaces.
    private static let exemptNamespaces: Set = ["L10n", "DishTokens"]

    // MARK: - Bidirectional Shrinking Ratchets (burn non-RT debt to `[:]` by Wave 5)

    private static let aggregateLocRatchet: [String: Int] = [
        "AppModel": 5850,
        "HTTPClient": 890,
        "MediaReceiveRunner": 890,
        "MoonlightConnectionManager": 1450,
        "SatelliteClient": 1330,
        "ScreenAudioPlayer": 870,
        "ScreenMediaClient": 850,
        "ScreenSessionManager": 2180,
        "WifiConnectionManager": 2520
    ]

    private static let fileSpanRatchet: [String: Int] = [
        "AppModel": 26,
        "GameControllerInput": 5,
        "HTTPClient": 3,
        "MoonlightConnectionManager": 7,
        "SatelliteClient": 5,
        "ScreenSessionManager": 6,
        "WifiConnection": 4,
        "WifiConnectionManager": 10
    ]

    private static let storedPropsRatchet: [String: Int] = [
        "AppModel": 88,
        "MediaReceiveRunner": 56,
        "MoonlightConnection": 19,
        "MoonlightConnectionManager": 44,
        "NavigationStore": 19,
        "SatelliteClient": 45,
        "ScreenMediaClient": 26,
        "ScreenSessionManager": 60,
        "WifiConnection": 47,
        "WifiConnectionManager": 47
    ]

    private static let crossExtMutableVarRatchet: [String: Int] = [
        "AppModel": 38,
        "MediaReceiveRunner": 53,
        "MoonlightConnectionManager": 30,
        "MoonlightVideoReassembler": 13,
        "ScreenSessionManager": 56,
        "WifiConnection": 44,
        "WifiConnectionManager": 33
    ]

    private static let ticketFilenameRatchet: Set = [
        "Sources/DishEngine/AppModel+D103D104.swift",
        "Sources/DishEngine/AppModel+D98ToD102.swift",
        "Sources/DishEngine/AppModel+StreamDomainSplit.swift"
    ]

    func testAggregateTypeLineCountsStayWithinBudget() throws {
        let metrics = try TypeScanner.scan(under: "Sources")
        var offenders: [String] = []
        var exceededNames: Set<String> = []
        for (name, entry) in metrics.sorted(by: { $0.key < $1.key }) where !Self.exemptNamespaces.contains(name) {
            let cap = entry.isStateful ? 750 : 1000
            guard entry.aggregateLoc > cap else { continue }
            exceededNames.insert(name)
            let allowed = Self.aggregateLocRatchet[name] ?? cap
            if entry.aggregateLoc > allowed {
                offenders.append("\(name): \(entry.aggregateLoc) LOC > allowed \(allowed)")
            }
        }
        XCTAssertEqual(offenders, [], "split sprawling types into focused collaborators instead of +*.swift extensions")
        let stale = Set(Self.aggregateLocRatchet.keys).subtracting(exceededNames).sorted()
        XCTAssertEqual(stale, [], "remove cleaned types from aggregateLocRatchet")
    }

    func testStatefulTypesRespectFileSpanCeiling() throws {
        let metrics = try TypeScanner.scan(under: "Sources")
        var offenders: [String] = []
        var exceededNames: Set<String> = []
        for (name, entry) in metrics.sorted(by: { $0.key < $1.key }) where entry.isStateful {
            let cap = Self.rtHotPathClasses.contains(name) ? 4 : 2
            guard entry.files.count > cap else { continue }
            exceededNames.insert(name)
            let allowed = Self.fileSpanRatchet[name] ?? cap
            if entry.files.count > allowed {
                offenders.append("\(name): \(entry.files.count) files > allowed \(allowed)")
            }
        }
        XCTAssertEqual(offenders, [], "keep stateful classes to <= 2 files (<= 4 for documented RT hot-path classes)")
        let stale = Set(Self.fileSpanRatchet.keys).subtracting(exceededNames).sorted()
        XCTAssertEqual(stale, [], "remove cleaned types from fileSpanRatchet")
    }

    func testStatefulTypesRespectStoredPropertyCap() throws {
        let metrics = try TypeScanner.scan(under: "Sources")
        var offenders: [String] = []
        var exceededNames: Set<String> = []
        for (name, entry) in metrics.sorted(by: { $0.key < $1.key }) where entry.isStateful {
            let cap = Self.rtHotPathClasses.contains(name) ? 25 : 18
            guard entry.storedProps > cap else { continue }
            exceededNames.insert(name)
            let allowed = Self.storedPropsRatchet[name] ?? cap
            if entry.storedProps > allowed {
                offenders.append("\(name): \(entry.storedProps) stored props > allowed \(allowed)")
            }
        }
        XCTAssertEqual(offenders, [], "group flat properties into cohesive value structs or collaborators")
        let stale = Set(Self.storedPropsRatchet.keys).subtracting(exceededNames).sorted()
        XCTAssertEqual(stale, [], "remove cleaned types from storedPropsRatchet")
    }

    func testMultiFileClassesRespectCrossExtensionMutableStateCap() throws {
        let metrics = try TypeScanner.scan(under: "Sources")
        var offenders: [String] = []
        var exceededNames: Set<String> = []
        for (name, entry) in metrics.sorted(by: { $0.key < $1.key }) where entry.isStateful && entry.files.count > 1 {
            guard entry.nonPrivateMutableVars > 4 else { continue }
            exceededNames.insert(name)
            let allowed = Self.crossExtMutableVarRatchet[name] ?? 4
            if entry.nonPrivateMutableVars > allowed {
                offenders.append("\(name): \(entry.nonPrivateMutableVars) non-private mutable vars > allowed \(allowed)")
            }
        }
        XCTAssertEqual(offenders, [], "keep mutable state private to its owning type rather than widening for extensions")
        let stale = Set(Self.crossExtMutableVarRatchet.keys).subtracting(exceededNames).sorted()
        XCTAssertEqual(stale, [], "remove cleaned types from crossExtMutableVarRatchet")
    }

    func testSourceFilenamesUseDomainNamesNotTicketOrRoundTags() throws {
        let regex = try NSRegularExpression(pattern: #"(\+D\d+|\+Round\d+|\+Dish\d+|\+Phase\d+|\+StreamDomainSplit)"#)
        var matched: Set<String> = []
        var unexpected: [String] = []
        for file in RepoFiles.swiftFiles(under: "Sources") {
            let range = NSRange(file.startIndex..., in: file)
            if regex.firstMatch(in: file, range: range) != nil {
                matched.insert(file)
                if !Self.ticketFilenameRatchet.contains(file) {
                    unexpected.append(file)
                }
            }
        }
        XCTAssertEqual(unexpected, [], "use domain-descriptive filenames rather than ticket/round tags")
        let stale = Self.ticketFilenameRatchet.subtracting(matched).sorted()
        XCTAssertEqual(stale, [], "remove retired ticket-named files from ticketFilenameRatchet")
    }
}

private struct TypeMetric {
    var kind = ""
    var files: Set<String> = []
    var aggregateLoc = 0
    var storedProps = 0
    var nonPrivateMutableVars = 0

    var isStateful: Bool {
        kind == "class" || kind == "actor"
    }
}

private enum TypeScanner {
    private static let declPattern =
        #"^\s*(?:(?:public|package|internal|fileprivate|private|open|final|indirect|nonisolated)\s+)*"#
        + #"(class|actor|struct|enum)\s+([A-Z]\w*)\b"#
    private static let extPattern =
        #"^\s*(?:(?:public|package|internal|fileprivate|private|nonisolated)\s+)*extension\s+([A-Z]\w*)\b"#
    private static let propPattern =
        #"^(?:@\w+(?:\([^)]*\))?\s+)*"#
        + #"(?:(?:public|package|internal|fileprivate|private|weak|unowned|lazy|nonisolated)\s+)*"#
        + #"(?:(?:private|fileprivate|internal|package)\(set\)\s+)?(var|let)\s+([a-zA-Z_]\w*)\b"#

    private struct RegexBag {
        let decl: NSRegularExpression
        let ext: NSRegularExpression
        let prop: NSRegularExpression
        let staticDecl: NSRegularExpression
        let privateDecl: NSRegularExpression
    }

    static func scan(under root: String) throws -> [String: TypeMetric] {
        let bag = try RegexBag(
            decl: NSRegularExpression(pattern: declPattern),
            ext: NSRegularExpression(pattern: extPattern),
            prop: NSRegularExpression(pattern: propPattern),
            staticDecl: NSRegularExpression(pattern: #"\bstatic\b|\bclass\s+(?:var|let)\b"#),
            privateDecl: NSRegularExpression(
                pattern: #"(?:^|\s)(?:private|fileprivate)\b(?!\s*\(set\))|\b(?:private|fileprivate)\(set\)\b"#
            )
        )
        var results: [String: TypeMetric] = [:]
        for file in RepoFiles.swiftFiles(under: root) {
            let clean = SwiftLexStripper.strip(try RepoFiles.read(file))
            let lines = clean.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            scanFile(file: file, lines: lines, bag: bag, into: &results)
        }
        return results
    }

    private static func scanFile(
        file: String,
        lines: [String],
        bag: RegexBag,
        into results: inout [String: TypeMetric]
    ) {
        var depth = 0
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if depth == 0, let header = matchTypeHeader(line, bag: bag) {
                let end = scanTypeBlock(file: file, lines: lines, start: index, header: header, bag: bag, into: &results)
                index = end + 1
                continue
            }
            depth += braceDelta(line)
            index += 1
        }
    }

    private static func matchTypeHeader(_ line: String, bag: RegexBag) -> (kind: String, name: String)? {
        let full = NSRange(line.startIndex..., in: line)
        if let match = bag.decl.firstMatch(in: line, range: full),
           let kindRange = Range(match.range(at: 1), in: line),
           let nameRange = Range(match.range(at: 2), in: line)
        {
            return (String(line[kindRange]), String(line[nameRange]))
        }
        if let match = bag.ext.firstMatch(in: line, range: full),
           let nameRange = Range(match.range(at: 1), in: line)
        {
            return ("extension", String(line[nameRange]))
        }
        return nil
    }

    private static func scanTypeBlock(
        file: String,
        lines: [String],
        start: Int,
        header: (kind: String, name: String),
        bag: RegexBag,
        into results: inout [String: TypeMetric]
    ) -> Int {
        var bdepth = 0
        var opened = false
        var cursor = start
        var stored = 0
        var pubVars = 0
        while cursor < lines.count {
            let line = lines[cursor]
            let prev = bdepth
            for ch in line {
                if ch == "{" {
                    bdepth += 1
                    opened = true
                } else if ch == "}" {
                    bdepth -= 1
                }
            }
            if prev == 1, header.kind != "extension" {
                let counted = countProperty(lines: lines, index: cursor, bag: bag)
                stored += counted.stored
                pubVars += counted.nonPrivateVar
            }
            if opened, bdepth <= 0 {
                break
            }
            cursor += 1
        }
        var entry = results[header.name] ?? TypeMetric()
        if header.kind != "extension", entry.kind.isEmpty {
            entry.kind = header.kind
        }
        entry.files.insert(file)
        entry.aggregateLoc += cursor - start + 1
        entry.storedProps += stored
        entry.nonPrivateMutableVars += pubVars
        results[header.name] = entry
        return cursor
    }

    private static func countProperty(lines: [String], index: Int, bag: RegexBag) -> (stored: Int, nonPrivateVar: Int) {
        let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
        let full = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = bag.prop.firstMatch(in: trimmed, range: full),
              let kwRange = Range(match.range(at: 1), in: trimmed),
              bag.staticDecl.firstMatch(in: trimmed, range: full) == nil else { return (0, 0) }
        if let braceIdx = trimmed.firstIndex(of: "{"), !trimmed[..<braceIdx].contains("=") {
            let window = lines[index ..< min(lines.count, index + 3)].joined(separator: " ")
            if !window.contains("didSet"), !window.contains("willSet") {
                return (0, 0)
            }
        }
        let isVar = trimmed[kwRange] == "var"
        let isPrivate = bag.privateDecl.firstMatch(in: trimmed, range: full) != nil
        return (1, isVar && !isPrivate ? 1 : 0)
    }

    private static func braceDelta(_ line: String) -> Int {
        var delta = 0
        for ch in line {
            if ch == "{" {
                delta += 1
            } else if ch == "}" {
                delta -= 1
            }
        }
        return delta
    }
}

private enum SwiftLexStripper {
    static func strip(_ source: String) -> String {
        let chars = Array(source)
        let count = chars.count
        var out: [Character] = []
        out.reserveCapacity(count)
        var idx = 0
        while idx < count {
            if chars[idx] == "/", idx + 1 < count, chars[idx + 1] == "/" {
                idx = skipLineComment(chars, from: idx)
            } else if chars[idx] == "/", idx + 1 < count, chars[idx + 1] == "*" {
                idx = skipBlockComment(chars, from: idx, into: &out)
            } else if chars[idx] == "#", let next = skipRawString(chars, from: idx, into: &out) {
                idx = next
            } else if chars[idx] == "\"", idx + 2 < count, chars[idx + 1] == "\"", chars[idx + 2] == "\"" {
                idx = skipMultilineString(chars, from: idx, into: &out)
            } else if chars[idx] == "\"" {
                idx = skipString(chars, from: idx, into: &out)
            } else {
                out.append(chars[idx])
                idx += 1
            }
        }
        return String(out)
    }

    private static func skipLineComment(_ chars: [Character], from start: Int) -> Int {
        var idx = start
        while idx < chars.count, chars[idx] != "\n" {
            idx += 1
        }
        return idx
    }

    private static func skipBlockComment(_ chars: [Character], from start: Int, into out: inout [Character]) -> Int {
        var idx = start + 2
        var depth = 1
        while idx < chars.count, depth > 0 {
            if chars[idx] == "/", idx + 1 < chars.count, chars[idx + 1] == "*" {
                depth += 1
                idx += 2
            } else if chars[idx] == "*", idx + 1 < chars.count, chars[idx + 1] == "/" {
                depth -= 1
                idx += 2
            } else {
                if chars[idx] == "\n" {
                    out.append("\n")
                }
                idx += 1
            }
        }
        return idx
    }

    private static func skipMultilineString(_ chars: [Character], from start: Int, into out: inout [Character]) -> Int {
        var idx = start + 3
        while idx + 2 < chars.count {
            if chars[idx] == "\"", chars[idx + 1] == "\"", chars[idx + 2] == "\"" {
                idx += 3
                break
            }
            if chars[idx] == "\n" {
                out.append("\n")
            }
            idx += 1
        }
        out.append("\"")
        out.append("\"")
        return idx
    }

    private static func skipRawString(_ chars: [Character], from start: Int, into out: inout [Character]) -> Int? {
        var idx = start
        while idx < chars.count, chars[idx] == "#" {
            idx += 1
        }
        let hashes = idx - start
        guard idx < chars.count, chars[idx] == "\"" else { return nil }
        idx += 1
        while idx < chars.count {
            if chars[idx] == "\"", matchesHashes(chars, from: idx + 1, count: hashes) {
                idx += 1 + hashes
                break
            }
            if chars[idx] == "\n" {
                out.append("\n")
            }
            idx += 1
        }
        out.append("\"")
        out.append("\"")
        return idx
    }

    private static func matchesHashes(_ chars: [Character], from start: Int, count: Int) -> Bool {
        guard start + count <= chars.count else { return false }
        for offset in 0 ..< count where chars[start + offset] != "#" {
            return false
        }
        return true
    }

    private static func skipString(_ chars: [Character], from start: Int, into out: inout [Character]) -> Int {
        var idx = start + 1
        while idx < chars.count, chars[idx] != "\"" {
            if chars[idx] == "\\", idx + 1 < chars.count {
                idx += 2
            } else {
                if chars[idx] == "\n" {
                    out.append("\n")
                }
                idx += 1
            }
        }
        if idx < chars.count {
            idx += 1
        }
        out.append("\"")
        out.append("\"")
        return idx
    }
}
