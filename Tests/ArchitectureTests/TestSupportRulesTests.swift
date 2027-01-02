// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Shared test helpers live once under `Tests/Support/DishTestSupport`, and
/// tests wait on observable state rather than counting `Task.yield()` turns.
final class TestSupportRulesTests: XCTestCase {

    private static let sharedWait = "Tests/Support/DishTestSupport/Waiting.swift"

    private static let pause = [
        #"(?:_\s*=\s*)?(?:try[?!]?\s+)?(?:await\s+)?"#,
        #"(?:(?:Task|Thread)\.sleep|Task\.yield|\bu?sleep|RunLoop[^\n{}]*\.run|CFRunLoopRunInMode)\([^\n]*\)"#
    ].joined()

    /// A loop that only pauses and checks a synchronous condition.
    private static let wait = [
        #"(?:\b(?:while|for|repeat)\b[^\n]*|(?m:^)[ \t]*(?:while|for)\b(?:[^{}]|\{[^{}\n]*\}(?![ \t]*\n))*)\{\s*"#,
        #"(?:(?:if|guard)\b(?![^\n]*\bawait\b)[^\n]*\{\s*return[^\n}]*\s*\}\s*)*"#,
        "(?:\(pause)\\s*)+\\}"
    ].joined()

    func testATestWaitsWithTheSharedWaitAlone() throws {
        let files = RepoFiles.swiftFiles(under: "Tests").filter {
            $0 != Self.sharedWait && !$0.hasPrefix("Tests/ArchitectureTests/")
        }
        XCTAssertGreaterThan(files.count, 100, "the sweep must read the test targets")
        for file in files {
            XCTAssertEqual(try Self.waits(in: RepoFiles.read(file)), [], "\(file): use waitUntil / waitUntilOnRunLoop from DishTestSupport")
        }
        XCTAssertEqual(try Self.waits(in: RepoFiles.read(Self.sharedWait)).count, 2, "Waiting.swift holds both shared wait helpers")
    }

    /// `Task.yield()` promises no scheduling order across tasks; wait for the
    /// state transition instead.
    func testNoTestCountsOnAYield() throws {
        for file in RepoFiles.swiftFiles(under: "Tests") where !file.hasPrefix("Tests/ArchitectureTests/") {
            let yields = try RepoFiles.offendingLines(in: file) {
                !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") && $0.contains("Task.yield()")
            }
            XCTAssertEqual(yields, [], "\(file): wait for what the task does instead of counting Task.yield()")
        }
    }

    func testTheRuleKnowsAWaitByAnyShape() throws {
        let waits = [
            "while Date() < end {\n if done() {\n return true\n }\n try? await Task.sleep(nanoseconds: 1)\n }",
            "while true {\n guard !done() else { return true }\n usleep(100)\n }",
            "while !boxes.contains { $0.isFull }, Date() < end {\n Thread.sleep(forTimeInterval: 0.05)\n }",
            "for _ in 0 ..< 200 where !done() {\n try await Task.sleep(for: .milliseconds(10))\n await Task.yield()\n }",
            "while !done() {\n RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))\n }",
            "repeat {\n CFRunLoopRunInMode(.defaultMode, 0.01, false)\n } while !done()"
        ]
        let others = [
            "while Date() < end {\n if try await answers() {\n return true\n }\n try? await Task.sleep(nanoseconds: 1)\n }",
            "for tick in 0 ..< 3 {\n send(tick)\n Thread.sleep(forTimeInterval: 0.005)\n }",
            "while !taken {\n Thread.sleep(forTimeInterval: 0.0001)\n taken = ring.push(event)\n }"
        ]
        for sample in waits {
            XCTAssertEqual(try Self.waits(in: sample), [1], sample)
        }
        for other in others {
            XCTAssertEqual(try Self.waits(in: other), [], other)
        }
    }

    private static func waits(in source: String) throws -> [Int] {
        let regex = try NSRegularExpression(pattern: wait)
        return regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
            Range(match.range, in: source).map { source[..<$0.lowerBound].count { $0 == "\n" } + 1 }
        }
    }
}
