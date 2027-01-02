// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Static architecture guards enforcing `dish-ios` hot-path lock, allocation,
/// and autoreleasepool invariants across every hot-path directory so fixed
/// violations cannot regress.
final class HotPathGuardTests: XCTestCase {

    private static let hotPathDirectories = [
        "Sources/DishEngine/Input",
        "Sources/DishEngine/Screen",
        "Sources/DishEngine/Moonlight",
        "Sources/DishCore/Screen",
        "Sources/DishCore/Moonlight",
        "Sources/DishSharedUI/Picture",
        "Sources/DishTV/Play"
    ]

    private static let hotPathIndividualFiles = [
        "Sources/DishEngine/Network/SendGate.swift",
        "Sources/DishEngine/Network/SatelliteClient.swift",
        "Sources/DishEngine/Network/SatelliteClient+IO.swift",
        "Sources/DishEngine/Network/SatelliteClient+Sender.swift",
        "Sources/DishEngine/Network/SatelliteClient+Streams.swift"
    ]

    /// Hot-loop files with the enclosing loop/callback symbol whose body MUST
    /// actually invoke `autoreleasepool {` (verified structurally, not by flat
    /// substring search).
    private static let autoreleaseScopedBodies: [(file: String, anchor: String)] = [
        ("Sources/DishSharedUI/Picture/PictureMetalRenderer.swift", "func draw("),
        ("Sources/DishSharedUI/Picture/PictureRenderDriver.swift", "func tick("),
        ("Sources/DishEngine/Screen/ScreenMediaClient+Loop.swift", "while client.running.load(ordering: .acquiring)"),
        ("Sources/DishEngine/Network/SatelliteClient+IO.swift", "while let client = self"),
        ("Sources/DishEngine/Network/SatelliteClient+Sender.swift", "while sendRunning.load(ordering: .acquiring)"),
        ("Sources/DishEngine/Screen/VideoDecodeCallbackContext.swift", "videoToolboxStaticOutputCallback"),
        ("Sources/DishEngine/Moonlight/MoonlightUdp.swift", "func drainIncoming("),
        ("Sources/DishEngine/Moonlight/MoonlightUdp.swift", "func discardIncoming("),
        ("Sources/DishEngine/Moonlight/MoonlightControlSession+Loop.swift", "while keepRunning"),
        ("Sources/DishEngine/Moonlight/MoonlightMediaReceiver.swift", "while running.load(ordering: .acquiring)")
    ]

    private static let bannedPrimitives = [
        "Mutex<",
        "Mutex(",
        "NSLock(",
        "os_unfair_lock",
        "OSAllocatedUnfairLock",
        "DispatchSemaphore",
        ".sync {",
        "pthread_mutex",
        "NSRecursiveLock",
        "NSCondition"
    ]

    func testHotPathFilesUseNoRawLocksSemaphoresSyncOrSchedYield() throws {
        var files = Set(Self.hotPathIndividualFiles)
        for directory in Self.hotPathDirectories {
            for path in RepoFiles.swiftFiles(under: directory) {
                files.insert(path)
            }
        }
        XCTAssertGreaterThanOrEqual(files.count, 40, "guard must cover all hot-path directories")
        for file in files.sorted() {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                let hasBanned = Self.bannedPrimitives.contains { trimmed.contains($0) }
                // PadRecord's main-actor diagnostics seqlock reader is allowed to yield on torn retry;
                // real-time audio/send/media/input/moonlight hot-path files must never spin-yield.
                let hasHotSchedYield = file != "Sources/DishEngine/Input/PadRecord.swift" && trimmed.contains("sched_yield(")
                return hasBanned || hasHotSchedYield
            }
            XCTAssertEqual(offenders, [], "\(file) must not use raw locks, DispatchSemaphore, .sync {, or sched_yield")
        }
    }

    func testHotLoopBodiesStructurallyScopeObjCTemporariesInAutoreleasepool() throws {
        for entry in Self.autoreleaseScopedBodies {
            let source = try RepoFiles.read(entry.file)
            let body = try XCTUnwrap(
                Self.extractBraceBody(containing: entry.anchor, in: source),
                "\(entry.file) must contain hot loop/callback anchor '\(entry.anchor)'"
            )
            XCTAssertTrue(
                body.contains("autoreleasepool {"),
                "\(entry.file) anchor '\(entry.anchor)' must scope per-iteration ObjC temporaries inside `autoreleasepool {`"
            )
        }
    }

    func testOutboundTxRingReplacesBlockingSendGate() throws {
        let source = try RepoFiles.read("Sources/DishEngine/Network/SendGate.swift")
        XCTAssertTrue(source.contains("final class OutboundTxRing"), "SendGate.swift must provide lock-free OutboundTxRing")
        XCTAssertFalse(source.contains("final class SendGate"), "legacy blocking SendGate must remain deleted")
    }

    /// Finds the first non-comment line matching `anchor`, locates its opening
    /// `{`, and returns the balanced brace-enclosed body text.
    private static func extractBraceBody(containing anchor: String, in source: String) -> String? {
        let lines = source.components(separatedBy: "\n")
        var startLineIndex: Int?
        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("//") else { continue }
            if line.contains(anchor) {
                startLineIndex = idx
                break
            }
        }
        guard let startLineIndex else { return nil }
        let tail = lines[startLineIndex...].joined(separator: "\n")
        guard let openBrace = tail.firstIndex(of: "{") else { return nil }
        var depth = 0
        var idx = openBrace
        while idx < tail.endIndex {
            let ch = tail[idx]
            if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return String(tail[openBrace ... idx])
                }
            }
            idx = tail.index(after: idx)
        }
        return nil
    }
}
