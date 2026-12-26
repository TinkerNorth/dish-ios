// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Static architecture guards enforcing `dish-ios` hot-path lock, allocation,
/// and autoreleasepool invariants so fixed violations cannot regress.
final class HotPathGuardTests: XCTestCase {

    private static let hotPathFiles = [
        "Sources/DishEngine/Network/SendGate.swift",
        "Sources/DishEngine/Network/SatelliteClient+Sender.swift",
        "Sources/DishEngine/Network/SatelliteClient+IO.swift",
        "Sources/DishEngine/Screen/AudioRingBuffer.swift",
        "Sources/DishEngine/Screen/ScreenAudioPlayer.swift",
        "Sources/DishEngine/Screen/ScreenMediaClient+Loop.swift",
        "Sources/DishEngine/Screen/VideoToolboxDecoder.swift",
        "Sources/DishEngine/Input/PadFeed.swift",
        "Sources/DishEngine/Input/PadRecord.swift",
        "Sources/Dish/UI/Kit/PictureSurfaceView.swift"
    ]

    private static let autoreleasePoolFiles = [
        "Sources/Dish/UI/Kit/PictureSurfaceView.swift",
        "Sources/DishEngine/Screen/ScreenMediaClient+Loop.swift",
        "Sources/DishEngine/Network/SatelliteClient+IO.swift",
        "Sources/DishEngine/Network/SatelliteClient+Sender.swift",
        "Sources/DishEngine/Screen/VideoToolboxDecoder.swift",
        "Sources/DishEngine/Moonlight/MoonlightUdp.swift"
    ]

    func testHotPathFilesUseNoRawLocksOrSchedYield() throws {
        let bannedLocks = ["Mutex<", "Mutex(", "NSLock(", "os_unfair_lock"]
        for file in Self.hotPathFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                let hasRawLock = bannedLocks.contains { trimmed.contains($0) }
                // PadRecord's main-actor diagnostics seqlock reader is allowed to yield on torn retry;
                // real-time audio/send/media/input hot-path files must never spin-yield.
                let hasHotSchedYield = file != "Sources/DishEngine/Input/PadRecord.swift" && trimmed.contains("sched_yield(")
                return hasRawLock || hasHotSchedYield
            }
            XCTAssertEqual(offenders, [], "\(file) must not use raw untracked locks or sched_yield on hot paths")
        }
    }

    func testHotLoopFilesScopeObjCTemporariesInAutoreleasepool() throws {
        for file in Self.autoreleasePoolFiles {
            let source = try RepoFiles.read(file)
            XCTAssertTrue(
                source.contains("autoreleasepool"),
                "\(file) must wrap per-frame/per-packet iterations in autoreleasepool"
            )
        }
    }

    func testOutboundTxRingReplacesBlockingSendGate() throws {
        let source = try RepoFiles.read("Sources/DishEngine/Network/SendGate.swift")
        XCTAssertTrue(source.contains("final class OutboundTxRing"), "SendGate.swift must provide lock-free OutboundTxRing")
        XCTAssertFalse(source.contains("final class SendGate"), "legacy blocking SendGate must remain deleted")
    }
}
