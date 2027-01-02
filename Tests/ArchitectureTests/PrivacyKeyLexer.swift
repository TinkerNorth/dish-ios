// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Balanced-delimiter lexer and comment stripper backing `PrivacyKeyScanner` (`X-18`).
extension PrivacyKeyScanner {
    static func scanKeySites(in source: String) -> [KeySite] {
        let chars = Array(source)
        var sites: [KeySite] = []
        var idx = 0
        var inString = false
        while idx < chars.count {
            if inString {
                idx = advanceInString(chars, from: idx, inString: &inString)
            } else if chars[idx] == "\"" {
                inString = true
                idx += 1
            } else if let site = scanSiteAt(idx, in: chars) {
                sites.append(site.site)
                idx = site.nextIdx
            } else {
                idx += 1
            }
        }
        return sites
    }

    static func scanSiteAt(_ idx: Int, in chars: [Character]) -> (site: KeySite, nextIdx: Int)? {
        if matchesKeyword("forKey:", at: idx, in: chars),
           !shouldIgnoreForKeyCall(before: idx, in: chars),
           let (arg, nextIdx) = readBalancedArgument(chars, from: idx + 7)
        {
            return (KeySite(expr: arg, offset: idx), nextIdx)
        }
        if matchesKeyword("@AppStorage(", at: idx, in: chars),
           let (arg, nextIdx) = readBalancedArgument(chars, from: idx + 12)
        {
            return (KeySite(expr: arg, offset: idx), nextIdx)
        }
        return nil
    }

    static func shouldIgnoreForKeyCall(before idx: Int, in chars: [Character]) -> Bool {
        var depth = 0
        var cursor = idx - 1
        while cursor >= 0 {
            if chars[cursor] == ")" {
                depth += 1
            } else if chars[cursor] == "(" {
                if depth == 0 {
                    break
                }
                depth -= 1
            }
            cursor -= 1
        }
        guard cursor > 0 else { return false }
        var end = cursor - 1
        while end >= 0, chars[end].isWhitespace {
            end -= 1
        }
        var start = end
        while start >= 0, isIdentChar(chars[start]) {
            start -= 1
        }
        return ignoredForKeyCallees.contains(String(chars[(start + 1) ... end]))
    }

    static func readBalancedArgument(_ chars: [Character], from start: Int) -> (String, Int)? {
        var idx = start
        while idx < chars.count, chars[idx].isWhitespace {
            idx += 1
        }
        let begin = idx
        var depth = 0
        var inString = false
        while idx < chars.count {
            if inString {
                idx = advanceInString(chars, from: idx, inString: &inString)
                continue
            }
            let ch = chars[idx]
            if ch == "\"" {
                inString = true
            } else if ch == "(" || ch == "[" || ch == "{" {
                depth += 1
            } else if ch == ")" || ch == "]" || ch == "}" {
                if ch == ")", depth == 0 {
                    return (String(chars[begin ..< idx]).trimmingCharacters(in: .whitespacesAndNewlines), idx + 1)
                }
                depth -= 1
            } else if ch == ",", depth == 0 {
                return (String(chars[begin ..< idx]).trimmingCharacters(in: .whitespacesAndNewlines), idx + 1)
            }
            idx += 1
        }
        return nil
    }

    static func advanceInString(_ chars: [Character], from idx: Int, inString: inout Bool) -> Int {
        if chars[idx] == "\\", idx + 1 < chars.count {
            return idx + 2
        }
        if chars[idx] == "\"" {
            inString = false
        }
        return idx + 1
    }

    static func matchesKeyword(_ keyword: String, at idx: Int, in chars: [Character]) -> Bool {
        let kw = Array(keyword)
        guard idx + kw.count <= chars.count else { return false }
        if idx > 0, isIdentChar(chars[idx - 1]), isIdentChar(kw[0]) {
            return false
        }
        return (0 ..< kw.count).allSatisfy { chars[idx + $0] == kw[$0] }
    }

    static func isIdentChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    static func isSimpleIdentifier(_ text: String) -> Bool {
        guard let first = text.first, first.isLetter || first == "_" else { return false }
        return text.allSatisfy(isIdentChar)
    }

    static func normalizeDotWhitespace(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s*\.\s*"#, with: ".", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func extractStringLiteralsAndPrefixes(from text: String) -> [String] {
        let chars = Array(text)
        var out: [String] = []
        var idx = 0
        while idx < chars.count {
            guard chars[idx] == "\"" else {
                idx += 1
                continue
            }
            let (literal, nextIdx) = readStringLiteralOrPrefix(chars, from: idx + 1)
            if !literal.isEmpty {
                out.append(literal)
            }
            idx = nextIdx
        }
        return out
    }

    static func readStringLiteralOrPrefix(_ chars: [Character], from start: Int) -> (String, Int) {
        var idx = start
        var buf: [Character] = []
        var sawInterpolation = false
        while idx < chars.count {
            let ch = chars[idx]
            if ch == "\"" {
                return (String(buf), idx + 1)
            }
            if ch == "\\", idx + 1 < chars.count {
                if chars[idx + 1] == "(" {
                    sawInterpolation = true
                    idx = skipBalancedParens(chars, from: idx + 2)
                } else {
                    if !sawInterpolation {
                        buf.append(chars[idx + 1])
                    }
                    idx += 2
                }
                continue
            }
            if !sawInterpolation {
                buf.append(ch)
            }
            idx += 1
        }
        return ("", idx)
    }

    static func skipBalancedParens(_ chars: [Character], from start: Int) -> Int {
        var idx = start
        var depth = 1
        var inString = false
        while idx < chars.count, depth > 0 {
            if inString {
                idx = advanceInString(chars, from: idx, inString: &inString)
            } else if chars[idx] == "\"" {
                inString = true
                idx += 1
            } else {
                depth += chars[idx] == "(" ? 1 : (chars[idx] == ")" ? -1 : 0)
                idx += 1
            }
        }
        return idx
    }

    static func readBalancedBlock(_ chars: [Character], open: Character, close: Character, from start: Int) -> String? {
        guard let end = findMatchingClose(chars, open: open, close: close, from: start) else { return nil }
        return String(chars[start ... end])
    }

    static func findMatchingClose(_ chars: [Character], open: Character, close: Character, from start: Int) -> Int? {
        guard start < chars.count, chars[start] == open else { return nil }
        var depth = 0
        var idx = start
        var inString = false
        while idx < chars.count {
            if inString {
                idx = advanceInString(chars, from: idx, inString: &inString)
            } else if chars[idx] == "\"" {
                inString = true
                idx += 1
            } else {
                if chars[idx] == open {
                    depth += 1
                } else if chars[idx] == close {
                    depth -= 1
                    if depth == 0 {
                        return idx
                    }
                }
                idx += 1
            }
        }
        return nil
    }

    static func callTargetName(in expr: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"^((?:[A-Z][A-Za-z0-9_]*\.)?[A-Za-z_][A-Za-z0-9_]*)\s*\("#) else {
            return nil
        }
        return captures(regex, group: 1, in: expr).first
    }

    static func qualifiedMembers(in expr: String) -> [(String, String)] {
        guard let regex = try? NSRegularExpression(pattern: #"\b([A-Z][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)\b"#) else {
            return []
        }
        return regex.matches(in: expr, range: NSRange(expr.startIndex..., in: expr)).compactMap { match in
            guard let typeRange = Range(match.range(at: 1), in: expr),
                  let memberRange = Range(match.range(at: 2), in: expr) else { return nil }
            return (String(expr[typeRange]), String(expr[memberRange]))
        }
    }

    static func simpleIdentifiers(in expr: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\b([A-Za-z_][A-Za-z0-9_]*)\b"#) else { return [] }
        return captures(regex, group: 1, in: expr)
    }

    static func captures(_ regex: NSRegularExpression, group: Int, in text: String) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: group), in: text).map { String(text[$0]) }
        }
    }

    static func enclosingFunctionName(before offset: Int, param: String, in source: String) -> String? {
        let prefix = String(source.prefix(offset))
        let escaped = NSRegularExpression.escapedPattern(for: param)
        let pattern = #"func\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(([^)]*\b\#(escaped)\s*:\s*String[^)]*)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return captures(regex, group: 1, in: prefix).last
    }

    static func extractLabeledArg(label: String, in argList: String) -> [String] {
        let escaped = NSRegularExpression.escapedPattern(for: label)
        let pattern = #"\b\#(escaped)\s*:\s*([^,\)]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return captures(regex, group: 1, in: argList)
    }

    static func stripCommentsPreservingStrings(_ source: String) -> String {
        let chars = Array(source)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var idx = 0
        var inString = false
        while idx < chars.count {
            if inString {
                out.append(chars[idx])
                if chars[idx] == "\\", idx + 1 < chars.count {
                    out.append(chars[idx + 1])
                    idx += 2
                } else {
                    if chars[idx] == "\"" {
                        inString = false
                    }
                    idx += 1
                }
            } else if chars[idx] == "\"" {
                inString = true
                out.append(chars[idx])
                idx += 1
            } else if chars[idx] == "/", idx + 1 < chars.count, chars[idx + 1] == "/" {
                while idx < chars.count, chars[idx] != "\n" {
                    idx += 1
                }
            } else if chars[idx] == "/", idx + 1 < chars.count, chars[idx + 1] == "*" {
                idx = skipBlockComment(chars, from: idx, into: &out)
            } else {
                out.append(chars[idx])
                idx += 1
            }
        }
        return String(out)
    }

    static func skipBlockComment(_ chars: [Character], from start: Int, into out: inout [Character]) -> Int {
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
