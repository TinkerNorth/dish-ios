// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Cross-fleet deterministic fallback artwork hash (`dish-design` errata §1.3).
/// Computes 64-bit unsigned FNV-1a over raw UTF-8 bytes with **ASCII-only**
/// uppercase folding (`0x41...0x5A |= 0x20`), never locale-dependent `.lowercased()`.
package enum DishFallbackArtHash {
    package static let fnvOffsetBasis: UInt64 = 0xCBF2_9CE4_8422_2325
    package static let fnvPrime: UInt64 = 0x0000_0100_0000_01B3
    package static let bucketCount = 8

    /// 64-bit unsigned FNV-1a over ASCII-lowercase UTF-8 bytes of `title`.
    package static func fnv1a64(_ title: String) -> UInt64 {
        var hash = fnvOffsetBasis
        for byte in title.utf8 {
            let folded: UInt8 = (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
            hash ^= UInt64(folded)
            hash &*= fnvPrime
        }
        return hash
    }

    /// Deterministic palette bucket in `0 ..< 8` (`Int(fnv1a64(title) & 7)`).
    package static func paletteIndex(for title: String) -> Int {
        Int(fnv1a64(title) & 7)
    }

    /// Strips leading English articles (`"The "`, `"A "`, `"An "`) case-insensitively
    /// for crisp 1–2 character monogram initials.
    package static func monogram(for title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = stripLeadingArticle(trimmed)
        let words = stripped
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == ":" })
            .filter { !$0.isEmpty }
        guard let first = words.first else { return "?" }
        if words.count >= 2, let second = words.dropFirst().first,
           let c1 = first.first, let c2 = second.first
        {
            return String([c1, c2]).uppercased()
        }
        return String(first.prefix(2)).uppercased()
    }

    private static func stripLeadingArticle(_ text: String) -> String {
        let lower = text.lowercased()
        for prefix in ["the ", "an ", "a "] where lower.hasPrefix(prefix) && text.count > prefix.count {
            return String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }
}
