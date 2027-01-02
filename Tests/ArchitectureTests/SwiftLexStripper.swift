// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Swift source with its comments and the contents of its string literals
/// taken out, line for line, for the tests that scan declarations.
enum SwiftLexStripper {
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
