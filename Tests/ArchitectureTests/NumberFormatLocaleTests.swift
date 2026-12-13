// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Every `String(format:` in protocol, engine, and mapper code must pass an
/// explicit `locale:` argument (`ProtocolConstants.posixLocale` for wire/PIN/hex
/// or an explicit display locale) so non-Latin numeral locales never corrupt
/// wire identifiers, PINs, or counters.
final class NumberFormatLocaleTests: XCTestCase {

    private static let roots = [
        "Sources/DishCore",
        "Sources/DishEngine",
        "Sources/Dish/UI/Mappers"
    ]

    func testEveryStringFormatPassesAnExplicitLocale() throws {
        var offenders: [String] = []
        for root in Self.roots {
            for file in RepoFiles.swiftFiles(under: root) {
                let source = try RepoFiles.read(file)
                let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                for (index, line) in lines.enumerated() {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.hasPrefix("//"), line.contains("String(format:") else { continue }
                    let window = lines[index ..< min(lines.count, index + 4)].joined(separator: " ")
                    if !window.contains("locale:") {
                        offenders.append("\(file):\(index + 1): \(trimmed)")
                    }
                }
            }
        }
        XCTAssertEqual(offenders, [], "String(format:) must pass an explicit locale:")
    }
}
