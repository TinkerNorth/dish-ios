// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Narrow-fake suite for `StreamSettingsSupport`: `PcStreamSettingsFacts`
/// packaging and `classifyActiveStreamDiagnosticFix`.
@MainActor
final class StreamSettingsSupportTests: XCTestCase {

    func testClassifyActiveStreamDiagnosticFixReadsTelemetryAndClassifier() {
        let screen = ScreenSessionManager.quiet()
        let blocked = PcScreenFact(
            id: "pc-1",
            pcName: "Den PC",
            stats: ScreenStreamStats(videoBlocked: true, hasPicture: false)
        )
        let fix = classifyActiveStreamDiagnosticFix(for: blocked, screen: screen)
        XCTAssertNotNil(fix)

        let healthy = PcScreenFact(
            id: "pc-2",
            pcName: "Office PC",
            stats: ScreenStreamStats(hasPicture: true)
        )
        screen.applyIncomingStats(
            ScreenStreamStats(width: 1920, height: 1080, fps: 60, latencyMs: 8, lossPercent: 0, hasPicture: true),
            for: "pc-2"
        )
        XCTAssertNil(classifyActiveStreamDiagnosticFix(for: healthy, screen: screen))
    }

    func testPcStreamSettingsFactsEquatesItsFields() {
        let gate = StreamCapabilityGate.resolve(
            display: ScreenDisplayMetrics(),
            device: FakeHardwareCaps(codecs: ["h264"], chroma444: false)
        )
        let facts = PcStreamSettingsFacts(
            current: .defaults,
            sparse: SparseStreamSettings(),
            inherited: .defaults,
            display: ScreenDisplayMetrics(),
            capabilityGate: gate
        )
        XCTAssertEqual(facts.current, .defaults)
        XCTAssertEqual(facts.sparse, SparseStreamSettings())
        XCTAssertEqual(facts.inherited, .defaults)
    }
}
