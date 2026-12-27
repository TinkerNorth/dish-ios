// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// One catalog, one funnel (CONTRIBUTING, "Touching the UI" and
/// "Translations"): every key `L10n` uses is in the catalog, every catalog
/// entry is used, every entry is translated into every language with its
/// placeholders intact, and no view holds an English literal.
final class LocalizationTests: XCTestCase {

    private static let languages: Set = ["bs", "de", "es", "fr", "pt-BR"]
    private static let funnel = "Sources/DishSharedUI/L10n"
    private static let reader = "Sources/DishSharedUI/L10n/StringCatalog.swift"
    private static let catalogPath = "Sources/DishSharedUI/Resources/Localizable.xcstrings"
    private static let allowedSpecifiers: Set = ["%%", "%@", "%lld"]

    private var usedKeys: Set<String> = []
    private var entries: [StringCatalogFile.Entry] = []
    private var sourceLanguage = ""

    override func setUpWithError() throws {
        usedKeys = try Set(RepoFiles.swiftFiles(under: Self.funnel).flatMap { try Self.keysUsed(in: RepoFiles.read($0)) })
        let catalog = try StringCatalogFile(Self.catalogPath)
        sourceLanguage = catalog.sourceLanguage
        entries = catalog.entries
    }

    // MARK: - Reading the two sources

    /// The literal passed to every `catalog.text("…")` and `catalog.format("…"`,
    /// however the formatter wrapped the call across lines.
    private static func keysUsed(in source: String) throws -> Set<String> {
        let regex = try NSRegularExpression(pattern: #"catalog\s*\.\s*(?:text|format)\s*\(\s*"((?:[^"\\]|\\.)*)""#)
        let matches = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
        return Set(matches.compactMap { match in Range(match.range(at: 1), in: source).map { String(source[$0]) } })
    }

    /// The format specifiers of a string, in order. An unknown specifier
    /// comes back as the percent sign and the character after it.
    private static func specifiers(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "%(?:%|@|lld|.)") else { return ["<bad regex>"] }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    // MARK: - The funnel and the catalog agree

    func testTheFunnelUsesEveryCatalogEntryAndNothingElse() {
        let catalogKeys = Set(entries.map(\.key))
        XCTAssertGreaterThan(usedKeys.count, 20, "the sweep must see the whole funnel")
        XCTAssertEqual(usedKeys.subtracting(catalogKeys).sorted(), [], "keys L10n uses that the catalog lacks")
        XCTAssertEqual(catalogKeys.subtracting(usedKeys).sorted(), [], "catalog entries no code uses")
    }

    func testKeysAreCFormatStringsFromASmallVocabulary() {
        for key in usedKeys {
            XCTAssertFalse(key.contains("\\"), "\(key): a key is a literal, never an interpolation or an escape")
            let unknown = Set(Self.specifiers(in: key)).subtracting(Self.allowedSpecifiers)
            XCTAssertEqual(unknown, [], "\(key) uses a specifier outside \(Self.allowedSpecifiers.sorted())")
        }
    }

    func testTheSourceLanguageIsEnglish() {
        XCTAssertEqual(sourceLanguage, "en")
    }

    // MARK: - Every entry, every language

    func testEveryEntryIsTranslatedIntoEveryLanguage() {
        for entry in entries {
            XCTAssertEqual(Self.languages.subtracting(entry.languages).sorted(), [], "\(entry.key) lacks languages")
            for (code, value) in entry.plain {
                XCTAssertFalse(value.isEmpty, "\(entry.key) is blank in \(code)")
            }
            for (code, forms) in entry.device {
                XCTAssertNotNil(forms["ipad"], "\(entry.key) in \(code) lacks the iPad form")
                XCTAssertNotNil(forms["other"], "\(entry.key) in \(code) lacks the form every other device reads")
                for (form, value) in forms {
                    XCTAssertFalse(value.isEmpty, "\(entry.key) is blank in \(code)/\(form)")
                }
            }
            for (code, forms) in entry.plural {
                XCTAssertNotNil(forms["one"], "\(entry.key) in \(code) lacks the singular")
                XCTAssertNotNil(forms["other"], "\(entry.key) in \(code) lacks the plural")
                if code == "bs" {
                    XCTAssertNotNil(forms["few"], "\(entry.key): Bosnian has a paucal form")
                }
                for (form, value) in forms {
                    XCTAssertFalse(value.isEmpty, "\(entry.key) is blank in \(code)/\(form)")
                }
            }
        }
    }

    func testEveryTranslationIsMarkedTranslated() {
        for entry in entries {
            XCTAssertEqual(Set(entry.states), ["translated"], entry.key)
        }
    }

    func testTranslationsKeepThePlaceholders() {
        for entry in entries {
            let expected = Self.specifiers(in: entry.key)
            for (code, value) in entry.plain {
                XCTAssertEqual(Self.specifiers(in: value), expected, "\(entry.key) in \(code)")
            }
            for (code, forms) in entry.plural {
                for (form, value) in forms {
                    XCTAssertEqual(Self.specifiers(in: value), expected, "\(entry.key) in \(code)/\(form)")
                }
            }
            for (code, forms) in entry.device {
                for (form, value) in forms {
                    XCTAssertEqual(Self.specifiers(in: value), expected, "\(entry.key) in \(code)/\(form)")
                }
            }
        }
    }

    // MARK: - An iPad reads its own device

    /// Every key whose English names the iPhone carries a device variation:
    /// the iPad's form in all five languages (and English), the same sentence
    /// with the iPad named, and the form every other device reads untouched.
    func testEveryKeyThatNamesTheIPhoneHasAnIPadForm() {
        let naming = entries.filter { $0.key.contains("iPhone") }
        XCTAssertGreaterThanOrEqual(naming.count, 19, "the sweep must see every key that names the iPhone")
        for entry in naming {
            XCTAssertEqual(Self.languages.subtracting(entry.device.keys).sorted(), [], "\(entry.key) lacks an iPad form")
            XCTAssertEqual(entry.device["en"]?["ipad"], entry.key.replacingOccurrences(of: "iPhone", with: "iPad"), entry.key)
            XCTAssertEqual(entry.device["en"]?["other"], entry.key, "\(entry.key): everything else reads the key as it is")
            for (code, forms) in entry.device {
                XCTAssertEqual(forms["ipad"]?.contains("iPhone"), false, "\(entry.key) in \(code): the iPad form names an iPhone")
                XCTAssertEqual(forms["ipad"]?.contains("iPad"), true, "\(entry.key) in \(code): the iPad form never names the iPad")
                XCTAssertEqual(forms["other"]?.contains("iPhone"), true, "\(entry.key) in \(code): the other form lost the iPhone")
            }
        }
    }

    /// A device form is a variation of a whole entry: no entry mixes a plain
    /// value with device forms in one language, which Xcode would not compile.
    func testNoLanguageHoldsBothAPlainValueAndDeviceForms() {
        for entry in entries {
            XCTAssertEqual(Set(entry.plain.keys).intersection(entry.device.keys).sorted(), [], entry.key)
        }
    }

    // MARK: - Nothing else reads the catalog or holds a word

    private static func isInTheFunnel(_ file: String) -> Bool {
        file.hasPrefix(funnel + "/")
    }

    func testOnlyTheCatalogReaderReadsTheTables() throws {
        let readers = ["localizedString(forKey", "String(localized", "NSLocalizedString(", "LocalizedStringKey"]
        let uiFiles = RepoFiles.swiftFiles(under: "Sources/Dish")
            + RepoFiles.swiftFiles(under: "Sources/DishSharedUI")
            + RepoFiles.swiftFiles(under: "Sources/DishTV")
        for file in uiFiles where file != Self.reader {
            let offenders = try RepoFiles.offendingLines(in: file) { line in readers.contains { line.contains($0) } }
            XCTAssertEqual(offenders, [], "the tables are read in StringCatalog.swift and nowhere else")
        }
    }

    func testOnlyTheFunnelNamesAKey() throws {
        let lookups = ["catalog.text(", "catalog.format(", "Bundle.module"]
        let uiFiles = RepoFiles.swiftFiles(under: "Sources/Dish")
            + RepoFiles.swiftFiles(under: "Sources/DishSharedUI")
            + RepoFiles.swiftFiles(under: "Sources/DishTV")
        for file in uiFiles where !Self.isInTheFunnel(file) && file != "Sources/DishSharedUI/Theme.swift" {
            let offenders = try RepoFiles.offendingLines(in: file) { line in lookups.contains { line.contains($0) } }
            XCTAssertEqual(offenders, [], "a key is named in the L10n files and nowhere else")
        }
    }

    /// The SwiftUI entry points that take words. A literal after one of
    /// them, other than the empty string, is English in a view.
    private static let literalEntryPoints = [
        "Text(\"", "Button(\"", "TextField(\"", "SecureField(\"", "Toggle(\"", "Picker(\"", "Label(\"", "Tab(\"", "Section(\"",
        "Menu(\"", "ContentUnavailableView(\"", ".navigationTitle(\"", ".navigationSubtitle(\"", ".accessibilityLabel(\"",
        "SectionEyebrow(title: \"", "Chip(text: \""
    ]

    private static func holdsALiteral(_ line: String) -> Bool {
        literalEntryPoints.contains { entry in
            var rest = line[...]
            while let range = rest.range(of: entry) {
                if rest[range.upperBound...].first != "\"" {
                    return true
                }
                rest = rest[range.upperBound...]
            }
            return false
        }
    }

    func testViewsHoldNoEnglishLiterals() throws {
        let uiFiles = RepoFiles.swiftFiles(under: "Sources/Dish") + RepoFiles.swiftFiles(under: "Sources/DishTV")
        for file in uiFiles where !Self.isInTheFunnel(file) {
            let offenders = try RepoFiles.offendingLines(in: file, where: Self.holdsALiteral)
            XCTAssertEqual(offenders, [], "a view reads its words from L10n")
        }
    }

    // MARK: - Dish 1.0 device variations & en-XA test fixture isolation (D-77)

    func testDish1DeviceVariationsCoverThisPhoneAndUnsupported() {
        let byKey = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0) })
        XCTAssertEqual(byKey["This phone"]?.device["en"]?["ipad"], "This iPad")
        XCTAssertEqual(byKey["This phone"]?.device["en"]?["other"], "This phone")
        XCTAssertEqual(byKey["Can’t be read on iPhone"]?.device["en"]?["ipad"], "Can’t be read on iPad")
        XCTAssertEqual(byKey["Can’t be read on iPhone"]?.device["en"]?["other"], "Can’t be read on iPhone")
    }

    func testPseudolocaleFixtureExistsAndNeverShipsInAppCatalog() throws {
        let appCatalog = try RepoFiles.read(Self.catalogPath)
        XCTAssertFalse(appCatalog.contains("\"en-XA\""), "en-XA pseudolocale must NEVER ship in Localizable.xcstrings")
        let fixturePath = "Tests/Fixtures/Dish_iOS_en_XA.xcstrings"
        let fixtureData = try Data(contentsOf: RepoFiles.url(fixturePath))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: fixtureData) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        XCTAssertGreaterThan(strings.count, 50, "en-XA pseudolocale test fixture must hold strings")
        let raw = try RepoFiles.read(fixturePath)
        XCTAssertTrue(raw.contains("\"en-XA\""), "en-XA fixture must contain en-XA pseudolocalizations")
    }
}
