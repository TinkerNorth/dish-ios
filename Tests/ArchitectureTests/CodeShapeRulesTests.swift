// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Keeps handlers named and readable: bans sprawling multi-statement inline
/// action closures (`Button { ... }` / `.onChange { ... }` / `.onAppear { ... }`)
/// in `Sources/Dish/UI/Pages`, `Sources/Dish/UI/Sheets`, and `Sources/Dish/UI/Play`
/// so pages remain concise declarative layouts delegating to named helpers.
final class CodeShapeRulesTests: XCTestCase {

    private static let uiRoots = [
        "Sources/Dish/UI/Pages",
        "Sources/Dish/UI/Sheets",
        "Sources/Dish/UI/Play",
        "Sources/DishTV/Pages",
        "Sources/DishTV/Sheets",
        "Sources/DishTV/Play"
    ]

    private static let maxInlineActionStatements = 4

    func testNoSprawlingInlineActionClosuresInViews() throws {
        let triggers = ["Button {", "RowButton {", ".onAppear {", ".onDisappear {", ".onChange("]
        var offenders: [String] = []
        for root in Self.uiRoots {
            for file in RepoFiles.swiftFiles(under: root) {
                let lines = try RepoFiles.read(file).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                for index in lines.indices {
                    let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !trimmed.hasPrefix("//"), triggers.contains(where: { trimmed.contains($0) }) else { continue }
                    let bodyLines = Self.closureStatementLines(lines: lines, startIndex: index)
                    if bodyLines > Self.maxInlineActionStatements {
                        offenders.append("\(file):\(index + 1): \(bodyLines) statements inline; extract a named method")
                    }
                }
            }
        }
        XCTAssertEqual(offenders, [], "extract multi-statement inline closures into named helper methods")
    }

    /// `LH-XPLAT-10` / `arch/03`: tvOS Play must NEVER bypass `PadFeed` +
    /// `GamepadInputProcessor` by reading `GCExtendedGamepad`, installing
    /// `pressedChangedHandler`, or polling `GCController.controllers()`.
    func testNoDirectGameControllerHardwarePollingInDishTV() throws {
        let banned = ["GCExtendedGamepad", "pressedChangedHandler", "GCController.controllers()"]
        var offenders: [String] = []
        for file in RepoFiles.swiftFiles(under: "Sources/DishTV") {
            let lines = try RepoFiles.read(file).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            for (index, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { continue }
                for token in banned where trimmed.contains(token) {
                    offenders.append("\(file):\(index + 1): banned direct GameController access '\(token)'")
                }
            }
        }
        XCTAssertEqual(offenders, [], "tvOS must route all controller input through DishEngine's PadFeed")
    }

    private static func closureStatementLines(lines: [String], startIndex: Int) -> Int {
        guard let openBrace = lines[startIndex].firstIndex(of: "{") else { return 0 }
        let afterBrace = lines[startIndex][lines[startIndex].index(after: openBrace)...]
        if afterBrace.contains("}") {
            return 1
        }
        var depth = 1
        var statements = 0
        var cursor = startIndex + 1
        while cursor < lines.count, depth > 0 {
            let trimmed = lines[cursor].trimmingCharacters(in: .whitespaces)
            for ch in trimmed {
                if ch == "{" {
                    depth += 1
                }
                if ch == "}" {
                    depth -= 1
                }
            }
            if depth > 0, !trimmed.isEmpty, !trimmed.hasPrefix("//"), !trimmed.hasPrefix("}") {
                statements += 1
            }
            cursor += 1
        }
        return statements
    }
}
