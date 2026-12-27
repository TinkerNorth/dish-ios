// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Every design value is a token (CONTRIBUTING, "Touching the UI"): a view
/// outside `Theme.swift` writes no raw colour, derives no colour from a
/// token, and sets no raw font size; DESIGN.md lists every token.
final class ThemeTokenTests: XCTestCase {

    private static let theme = "Sources/DishSharedUI/Theme.swift"
    private static let rawColours = [
        "Color(uiColor:", "UIColor(", "Color(red:", "Color(hex:", "Color(white:", "Color(.sRGB", "Color.white", "Color.black",
        "Color.gray", ".white.opacity(", ".black.opacity("
    ]
    private static let rawFonts = [".system(size:", "Font.system(", "Font.custom(", ".font(.system("]
    /// The cross-repo palette stays whole even where this client has no use
    /// for a name yet.
    private static let sharedPalette: Set = [
        "background", "surface", "surfaceDim", "primary", "primaryDark", "onPrimary", "onSurface", "muted",
        "outline", "success", "error", "warning", "cardStroke"
    ]

    private struct Token {
        let namespace: String
        let name: String

        var reference: String {
            "\(namespace).\(name)"
        }
    }

    private var viewFiles: [String] {
        (RepoFiles.swiftFiles(under: "Sources/Dish")
            + RepoFiles.swiftFiles(under: "Sources/DishSharedUI")
            + RepoFiles.swiftFiles(under: "Sources/DishTV"))
            .filter {
                $0 != Self.theme && !$0.hasPrefix("Sources/DishSharedUI/Picture/") && $0 != "Sources/DishTV/Play/TVPlayInputHost.swift"
            }
    }

    /// Every `static let` declared inside an `enum` of `Theme.swift`.
    private static func tokens() throws -> [Token] {
        var namespace = ""
        var seen: Set<String> = []
        var tokens: [Token] = []
        for rawLine in try RepoFiles.read(theme).split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("package enum ") {
                namespace = String(line.dropFirst("package enum ".count).prefix { $0 != " " })
            } else if line.hasPrefix("enum ") {
                namespace = String(line.dropFirst("enum ".count).prefix { $0 != " " })
            } else if rawLine.hasPrefix("}") {
                namespace = ""
            }
            let prefix: String
            if line.hasPrefix("package static let ") {
                prefix = "package static let "
            } else if line.hasPrefix("static let ") {
                prefix = "static let "
            } else {
                continue
            }
            guard !namespace.isEmpty else { continue }
            let name = String(line.dropFirst(prefix.count).prefix { $0 != " " && $0 != ":" })
            let ref = "\(namespace).\(name)"
            if seen.insert(ref).inserted {
                tokens.append(Token(namespace: namespace, name: name))
            }
        }
        return tokens
    }

    private func assertNoLine(matching needles: [String], message: String) throws {
        for file in viewFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { line in needles.contains { line.contains($0) } }
            XCTAssertEqual(offenders, [], message)
        }
    }

    func testAViewWritesNoRawColour() throws {
        try assertNoLine(matching: Self.rawColours, message: "a colour is a DishTheme token")
    }

    func testAViewDerivesNoColourFromAToken() throws {
        let regex = try NSRegularExpression(pattern: #"DishTheme\.\w+\.opacity\("#)
        for file in viewFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
            }
            XCTAssertEqual(offenders, [], "an alpha-tinted colour is its own token")
        }
    }

    func testAViewSetsNoRawFontSize() throws {
        try assertNoLine(matching: Self.rawFonts, message: "a font is a DishFont token (a Dynamic Type style, never a point size)")
    }

    /// A kit component draws from the tokens alone (CONTRIBUTING, "Touching
    /// the UI"): no raw spacing, padding, corner, frame or glyph size. A
    /// `DishSpace.` or `DishSize.` reference has no digit and passes.
    func testAKitComponentSetsNoRawSize() throws {
        let labels = "spacing|cornerRadius|width|height|size|minLength|minWidth|minHeight|lineWidth"
        let regex = try NSRegularExpression(pattern: #"(\b("# + labels + #"): *|\.padding\((\.\w+, *)?)[1-9]"#)
        for file in RepoFiles.swiftFiles(under: "Sources/Dish/UI/Kit") {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
            }
            XCTAssertEqual(offenders, [], "a kit size is a DishSize or DishSpace token")
        }
    }

    func testTheDesignDocumentListsEveryToken() throws {
        let design = try RepoFiles.read("DESIGN.md")
        let tokens = try Self.tokens()
        XCTAssertGreaterThan(tokens.count, 30, "the sweep must see both token sets")
        for token in tokens {
            XCTAssertTrue(design.contains("`\(token.reference)`"), "DESIGN.md lacks \(token.reference)")
        }
    }

    /// The code of a line: a whole-line comment names no token.
    private static func isCode(_ line: Substring) -> Bool {
        !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
    }

    /// A token is drawn by any code line under `Sources/Dish`, the theme's
    /// own components (`SectionEyebrow`, `StatusDot`) included; its
    /// declaration names it without the namespace, so it does not count.
    func testEveryTokenOutsideTheSharedPaletteIsDrawn() throws {
        let code = try (RepoFiles.swiftFiles(under: "Sources/Dish") + RepoFiles.swiftFiles(under: "Sources/DishSharedUI"))
            .map(RepoFiles.read)
            .flatMap { $0.split(separator: "\n") }
            .filter(Self.isCode)
        let sources = code.joined(separator: "\n")
        for token in try Self.tokens() where !(token.namespace == "DishTheme" && Self.sharedPalette.contains(token.name)) {
            let pattern = NSRegularExpression.escapedPattern(for: token.reference) + "\\b"
            XCTAssertNotNil(sources.range(of: pattern, options: .regularExpression), "\(token.reference) is declared but never drawn")
        }
    }

    /// Dish 1.0 exact token hex & geometry parity across DishTokens.swift,
    /// Theme.swift, and DESIGN.md (D-2, D-60, D-73, D-76).
    func testDish1TokensMatchGeneratedDishTokensAndDesignDoc() throws {
        let generated = try RepoFiles.read("Sources/DishTokens/DishTokens.swift")
        let theme = try RepoFiles.read(Self.theme)
        let design = try RepoFiles.read("DESIGN.md")

        XCTAssertTrue(theme.contains("import DishTokens"), "Theme.swift must back tokens from generated DishTokens")
        let expectedHexes: [(token: String, hex: String)] = [
            ("primary", "0x0D748E"),
            ("success", "0x197B39"),
            ("warning", "0x916019"),
            ("error", "0xC0392B"),
            ("pulse", "0xB83B77"),
            ("dimText", "0x8F8A80")
        ]
        for item in expectedHexes {
            XCTAssertTrue(generated.contains(item.hex), "DishTokens.swift missing \(item.token) \(item.hex)")
            XCTAssertTrue(design.contains("`\(item.hex)`"), "DESIGN.md missing \(item.token) \(item.hex)")
        }
        XCTAssertTrue(generated.contains("public static let card: CGFloat = 26"), "DishTokens iOS card radius must be 26 pt")
        XCTAssertTrue(theme.contains("static let cardCorner: CGFloat = DishTokens.DishRadius.card"))
        XCTAssertTrue(design.contains("| `DishSize.cardCorner` | 26 |"))
        XCTAssertTrue(generated.contains("increasedDark: DishHexColor(0xA4AFD3)"), "DishTokens must include D-60 Increase Contrast")
    }
}
