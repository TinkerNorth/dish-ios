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

    private static let leadingArticles: Set = ["the", "an", "a"]

    /// A fallback tile's one or two letters, by the rule all five Dish clients share:
    /// split on Unicode whitespace, drop a single leading English article when more
    /// than one word remains, root-locale upper-case, then take two grapheme clusters.
    package static func monogram(for title: String) -> String {
        let titleWords = title.split(whereSeparator: \.isWhitespace)
        let startsWithArticle = titleWords.count > 1 && leadingArticles.contains(titleWords[0].lowercased())
        let words = titleWords.dropFirst(startsWithArticle ? 1 : 0).map { $0.uppercased() }
        guard let first = words.first else { return "?" }
        guard words.count > 1 else { return String(first.prefix(2)) }
        return String(first.prefix(1) + words[1].prefix(1))
    }
}
