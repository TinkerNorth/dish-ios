// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Verifies D-73 OLED Low-Power Dim burn-in invariants:
/// - `dimBackground` is pure `#000000` (OLED pixels off)
/// - `dimText` is warm `#8F8A80` satisfying `B <= R && B <= G`
/// - `dimText` contrast ratio against `#000000` is >= 4.5:1 (WCAG AA)
/// - `DimCover.swift` contains zero cyan chrome (`primary`, `primaryDark`, `cardStroke`)
final class LowPowerColorsTests: XCTestCase {

    func testDimTokensSatisfyOledWarmnessAndWcagContrast() throws {
        let tokens = try RepoFiles.read("Sources/DishTokens/DishTokens.swift")
        let bgHex = try Self.extractHex(token: "dimBackground", from: tokens)
        let fgHex = try Self.extractHex(token: "dimText", from: tokens)

        XCTAssertEqual(bgHex, 0x000000, "dimBackground must be pure black #000000 for OLED panels")
        XCTAssertEqual(fgHex, 0x8F8A80, "dimText must be warm #8F8A80 (D-73)")

        let red = (fgHex >> 16) & 0xFF
        let green = (fgHex >> 8) & 0xFF
        let blue = fgHex & 0xFF
        XCTAssertLessThanOrEqual(blue, red, "OLED dimText must be warm: B <= R")
        XCTAssertLessThanOrEqual(blue, green, "OLED dimText must be warm: B <= G")

        let contrast = Self.wcagContrast(foreground: fgHex, background: bgHex)
        XCTAssertGreaterThanOrEqual(contrast, 4.5, "dimText contrast against #000000 must pass WCAG AA (>= 4.5:1)")
    }

    func testDimCoverDrawsZeroCyanChrome() throws {
        let dimCover = try RepoFiles.read("Sources/Dish/UI/Setup/DimCover.swift")
        let forbidden = ["DishTheme.primary", "DishTheme.primaryDark", "DishTheme.cardStroke", "DishTheme.outline"]
        let lines = dimCover.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        let code = lines.joined(separator: "\n")
        for token in forbidden {
            XCTAssertFalse(code.contains(token), "DimCover must contain zero cyan chrome (\(token)) per D-73")
        }
    }

    private static func extractHex(token: String, from source: String) throws -> UInt32 {
        let pattern = #"static let "# + token + #" = Color\(dishDark: DishHexColor\(0x([0-9A-Fa-f]{6})\)"#
        let regex = try NSRegularExpression(pattern: pattern)
        let match = try XCTUnwrap(regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)), "missing \(token)")
        let range = try XCTUnwrap(Range(match.range(at: 1), in: source))
        return try XCTUnwrap(UInt32(source[range], radix: 16))
    }

    private static func relativeLuminance(_ hex: UInt32) -> Double {
        func linear(_ channel: UInt32) -> Double {
            let s = Double(channel) / 255.0
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        let r = linear((hex >> 16) & 0xFF)
        let g = linear((hex >> 8) & 0xFF)
        let b = linear(hex & 0xFF)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    private static func wcagContrast(foreground: UInt32, background: UInt32) -> Double {
        let l1 = max(relativeLuminance(foreground), relativeLuminance(background))
        let l2 = min(relativeLuminance(foreground), relativeLuminance(background))
        return (l1 + 0.05) / (l2 + 0.05)
    }
}
