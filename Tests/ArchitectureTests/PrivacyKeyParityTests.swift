// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Mechanically verifies that EVERY persisted `UserDefaults` / `@AppStorage` key
/// in `Sources/` (both constants of arbitrary names and direct string literals)
/// is documented verbatim inside backticks (`` `key` ``) in `PRIVACY.md`,
/// failing closed if `PRIVACY.md` is missing (`X-18`).
final class PrivacyKeyParityTests: XCTestCase {

    func testPrivacyMdExistsAndDocumentsEveryPersistedKeyInBackticks() throws {
        let privacyUrl = RepoFiles.url("PRIVACY.md")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: privacyUrl.path),
            "PRIVACY.md must exist at repository root (fail closed)"
        )
        let privacy = try RepoFiles.read("PRIVACY.md")
        let extracted = try Self.extractPersistedKeysFromRepository()
        XCTAssertGreaterThanOrEqual(extracted.count, 40, "extractor must cover every UserDefaults store in Sources/")

        let report = Self.verifyParity(keys: extracted, privacyMarkdown: privacy)
        XCTAssertEqual(
            report,
            .ok,
            "Every persisted UserDefaults/@AppStorage key must be documented verbatim in backticks in PRIVACY.md"
        )
    }

    func testParityGuardFailsClosedOnMissingPrivacyFileAndBareProse() throws {
        XCTAssertEqual(
            Self.verifyParity(keys: ["wifi_list": ["A.swift"]], privacyMarkdown: nil),
            .missingPrivacyDocument,
            "missing PRIVACY.md must fail closed"
        )

        let directSource = """
        import Foundation
        func save(_ defaults: UserDefaults) {
            defaults.set(true, forKey: "undocumented_direct_literal")
            UserDefaults.standard.string(forKey: "another_direct_literal")
        }
        """
        let directKeys = try Self.extractPersistedKeys(from: ["Direct.swift": directSource])
        XCTAssertEqual(Set(directKeys.keys), ["undocumented_direct_literal", "another_direct_literal"])
        XCTAssertEqual(
            Self.verifyParity(keys: directKeys, privacyMarkdown: "Mentions undocumented_direct_literal in bare prose."),
            .undocumented(["another_direct_literal", "undocumented_direct_literal"]),
            "bare prose without backticks must NOT satisfy the guard"
        )
    }

    func testParityGuardDetectsArbitraryConstantsAndAppStorage() throws {
        let arbitraryConstSource = """
        import Foundation
        final class SecretStore {
            private static let x = "undocumented_arbitrary_const"
            func write(_ defaults: UserDefaults) {
                defaults.set("v", forKey: Self.x)
            }
        }
        """
        let arbitraryKeys = try Self.extractPersistedKeys(from: ["Secret.swift": arbitraryConstSource])
        XCTAssertEqual(Set(arbitraryKeys.keys), ["undocumented_arbitrary_const"])
        XCTAssertEqual(
            Self.verifyParity(keys: arbitraryKeys, privacyMarkdown: "`documented_other_key`"),
            .undocumented(["undocumented_arbitrary_const"]),
            "arbitrary constant names passed to forKey: must be resolved and rejected when undocumented"
        )

        let appStorageSource = """
        import SwiftUI
        struct DemoView: View {
            @AppStorage("app_storage_key") var flag = false
        }
        """
        let appStorageKeys = try Self.extractPersistedKeys(from: ["Demo.swift": appStorageSource])
        XCTAssertEqual(Set(appStorageKeys.keys), ["app_storage_key"])
        XCTAssertEqual(
            Self.verifyParity(keys: appStorageKeys, privacyMarkdown: "| `app_storage_key` | flag |"),
            .ok,
            "exact backtick-quoted key in PRIVACY.md satisfies parity"
        )
    }

    // MARK: - Parity Engine

    enum ParityResult: Equatable {
        case ok
        case missingPrivacyDocument
        case undocumented([String])
    }

    static func verifyParity(keys: [String: [String]], privacyMarkdown: String?) -> ParityResult {
        guard let privacyMarkdown, !privacyMarkdown.isEmpty else {
            return .missingPrivacyDocument
        }
        let backticks = extractBacktickSpans(from: privacyMarkdown)
        let missing = keys.keys.filter { key in
            if backticks.contains(key) {
                return true == false
            }
            if key.hasSuffix(":"), backticks.contains(where: { $0.hasPrefix(key) && $0.count > key.count }) {
                return false
            }
            return true
        }.sorted()
        return missing.isEmpty ? .ok : .undocumented(missing)
    }

    static func extractBacktickSpans(from markdown: String) -> Set<String> {
        guard let regex = try? NSRegularExpression(pattern: #"`([^`\r\n]+)`"#) else { return [] }
        let matches = regex.matches(in: markdown, range: NSRange(markdown.startIndex..., in: markdown))
        return Set(matches.compactMap { match in
            Range(match.range(at: 1), in: markdown).map { String(markdown[$0]) }
        })
    }

    static func extractPersistedKeysFromRepository() throws -> [String: [String]] {
        var sources: [String: String] = [:]
        for path in RepoFiles.swiftFiles(under: "Sources") {
            sources[path] = try RepoFiles.read(path)
        }
        return try extractPersistedKeys(from: sources)
    }

    static func extractPersistedKeys(from files: [String: String]) throws -> [String: [String]] {
        let stripped = files.mapValues(stripCommentsPreservingStrings)
        let constIndex = try buildConstantIndex(from: stripped)
        let forKeyRegex = try NSRegularExpression(pattern: #"forKey:\s*([^,\)\n]+)"#)
        let appStorageRegex = try NSRegularExpression(pattern: #"@AppStorage\(\s*([^,\)\n]+)"#)
        let strLiteralRegex = try NSRegularExpression(pattern: #""([^"\\]+)""#)
        let qualifiedRegex = try NSRegularExpression(pattern: #"\b([A-Z][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)\b"#)
        let identRegex = try NSRegularExpression(pattern: #"\b([A-Za-z_][A-Za-z0-9_]*)\b"#)

        var found: [String: Set<String>] = [:]
        for (path, source) in stripped {
            let localConsts = constIndex.byFile[path] ?? [:]
            for regex in [forKeyRegex, appStorageRegex] {
                for expr in captures(regex, group: 1, in: source) {
                    let resolved = resolveKeys(
                        in: expr,
                        localConsts: localConsts,
                        qualifiedConsts: constIndex.qualified,
                        strLiteralRegex: strLiteralRegex,
                        qualifiedRegex: qualifiedRegex,
                        identRegex: identRegex
                    )
                    for key in resolved where !key.isEmpty {
                        found[key, default: []].insert(path)
                    }
                }
            }
        }
        return found.mapValues { $0.sorted() }
    }

    private struct ConstantIndex {
        let byFile: [String: [String: String]]
        let qualified: [String: String]
    }

    private static func buildConstantIndex(from stripped: [String: String]) throws -> ConstantIndex {
        let typeRegex = try NSRegularExpression(pattern: #"\b(?:struct|class|enum|actor)\s+([A-Z][A-Za-z0-9_]*)\b"#)
        let constRegex = try NSRegularExpression(pattern: #"\blet\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*String)?\s*=\s*"([^"\\]+)""#)
        var byFile: [String: [String: String]] = [:]
        var qualified: [String: String] = [:]
        for (path, source) in stripped {
            let types = captures(typeRegex, group: 1, in: source)
            var fileMap: [String: String] = [:]
            let matches = constRegex.matches(in: source, range: NSRange(source.startIndex..., in: source))
            for match in matches {
                guard let nameRange = Range(match.range(at: 1), in: source),
                      let valueRange = Range(match.range(at: 2), in: source) else { continue }
                let name = String(source[nameRange])
                let value = String(source[valueRange])
                fileMap[name] = value
                for typeName in types {
                    qualified["\(typeName).\(name)"] = value
                }
            }
            byFile[path] = fileMap
        }
        return ConstantIndex(byFile: byFile, qualified: qualified)
    }

    private static func resolveKeys(
        in expr: String,
        localConsts: [String: String],
        qualifiedConsts: [String: String],
        strLiteralRegex: NSRegularExpression,
        qualifiedRegex: NSRegularExpression,
        identRegex: NSRegularExpression
    ) -> [String] {
        let literals = captures(strLiteralRegex, group: 1, in: expr)
        if !literals.isEmpty {
            return literals
        }
        var resolved: [String] = []
        let qMatches = qualifiedRegex.matches(in: expr, range: NSRange(expr.startIndex..., in: expr))
        for match in qMatches {
            guard let tRange = Range(match.range(at: 1), in: expr),
                  let mRange = Range(match.range(at: 2), in: expr) else { continue }
            let typeName = String(expr[tRange])
            let member = String(expr[mRange])
            if typeName == "Self", let val = localConsts[member] {
                resolved.append(val)
            } else if let val = qualifiedConsts["\(typeName).\(member)"] {
                resolved.append(val)
            }
        }
        if !resolved.isEmpty {
            return resolved
        }
        for ident in captures(identRegex, group: 1, in: expr) {
            if let val = localConsts[ident] {
                resolved.append(val)
            } else if ident == "key" || ident == "keys" {
                resolved.append(contentsOf: localConsts.filter { $0.key.hasSuffix("Key") || $0.key == "key" }.values)
            }
        }
        return resolved
    }

    private static func captures(_ regex: NSRegularExpression, group: Int, in text: String) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: group), in: text).map { String(text[$0]) }
        }
    }

    /// Strips `//` and `/* ... */` comments while preserving string literals intact.
    private static func stripCommentsPreservingStrings(_ source: String) -> String {
        let chars = Array(source)
        let count = chars.count
        var out: [Character] = []
        out.reserveCapacity(count)
        var idx = 0
        var inString = false
        while idx < count {
            let ch = chars[idx]
            if inString {
                out.append(ch)
                if ch == "\\", idx + 1 < count {
                    out.append(chars[idx + 1])
                    idx += 2
                    continue
                }
                if ch == "\"" {
                    inString = false
                }
                idx += 1
            } else if ch == "\"" {
                inString = true
                out.append(ch)
                idx += 1
            } else if ch == "/", idx + 1 < count, chars[idx + 1] == "/" {
                while idx < count, chars[idx] != "\n" {
                    idx += 1
                }
            } else if ch == "/", idx + 1 < count, chars[idx + 1] == "*" {
                idx = skipBlockComment(chars, from: idx, into: &out)
            } else {
                out.append(ch)
                idx += 1
            }
        }
        return String(out)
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
}
