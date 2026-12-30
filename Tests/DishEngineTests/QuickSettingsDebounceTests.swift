// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation
import XCTest
@testable import DishEngine

/// The 350 ms debounce of a stepped live quick setting has one owner, the
/// engine. Its pending fact is true from the step until the ticker fires, a
/// flush or a cancel, so a drawer holds no flag of its own that could outlive
/// the step it stood for.
@MainActor
final class QuickSettingsDebounceTests: XCTestCase {

    @MainActor
    private struct Stage {
        let container: AppContainer
        let ticker: ManualTicker

        var store: PlaySessionStore {
            container.playStore
        }

        var bitrate: StreamBitratePreset {
            container.playStore.activePictureFacts.quickSettings.bitrate
        }
    }

    private func makeStage() throws -> Stage {
        let ticker = ManualTicker()
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self), streamDebounceTicker: ticker)
        container.network.moonlight.activeVideoHostId = "pc-debounce"
        container.network.moonlight.activeVideoAppId = "game-1"
        return Stage(container: container, ticker: ticker)
    }

    func testASteppedSettingIsPendingUntilTheTickerFires() throws {
        let stage = try makeStage()
        defer { stage.container.shutdown() }
        XCTAssertFalse(stage.store.quickSettingsDebouncePending)

        stage.store.performQuickSettings(.updateDebounced { $0.bitrate = .mbps50 })
        XCTAssertTrue(stage.store.quickSettingsDebouncePending)
        XCTAssertEqual(stage.ticker.starts, [StreamSettingsCoordinator.liveDebounceSeconds])
        XCTAssertEqual(stage.bitrate, .auto, "a stepped setting is not applied before the ticker fires")

        stage.ticker.fire()
        XCTAssertFalse(stage.store.quickSettingsDebouncePending, "nothing is pending once the ticker has fired")
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.bitrate, .mbps50)
    }

    func testACancelDropsThePendingStepAndAFlushAppliesIt() throws {
        let stage = try makeStage()
        defer { stage.container.shutdown() }

        stage.store.performQuickSettings(.updateDebounced { $0.bitrate = .mbps35 })
        stage.store.performQuickSettings(.cancelDebounced)
        XCTAssertFalse(stage.store.quickSettingsDebouncePending)
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.bitrate, .auto)

        stage.store.performQuickSettings(.updateDebounced { $0.bitrate = .mbps20 })
        stage.store.performQuickSettings(.flushDebounced)
        XCTAssertFalse(stage.store.quickSettingsDebouncePending)
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.bitrate, .mbps20)
    }

    /// The sequence that left the Apple TV drawer stale: a step the ticker
    /// applied, then "Reset video to default". Nothing may be pending after
    /// either, or the drawer keeps the value that was reset.
    func testResetVideoAfterAnAppliedStepClearsTheOverrideAndLeavesNothingPending() throws {
        let stage = try makeStage()
        defer { stage.container.shutdown() }

        stage.store.performQuickSettings(.updateDebounced { $0.bitrate = .mbps50 })
        stage.ticker.fire()
        XCTAssertTrue(stage.store.playOverlayFacts.hasLiveVideoOverrides)
        XCTAssertFalse(stage.store.quickSettingsDebouncePending)

        stage.store.performQuickSettings(.resetVideo)
        XCTAssertEqual(stage.bitrate, .auto)
        XCTAssertFalse(stage.store.playOverlayFacts.hasLiveVideoOverrides)
        XCTAssertFalse(stage.store.quickSettingsDebouncePending)
    }

    func testResetVideoDropsAStepThatIsStillPending() throws {
        let stage = try makeStage()
        defer { stage.container.shutdown() }

        stage.store.performQuickSettings(.updateDebounced { $0.bitrate = .mbps50 })
        stage.store.performQuickSettings(.resetVideo)
        XCTAssertFalse(stage.store.quickSettingsDebouncePending)
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.bitrate, .auto)
    }

    /// A pending step is the active stream's: clearing what another PC's
    /// session left behind does not drop it.
    func testClearingAnotherPCsLiveOverridesLeavesTheActiveStreamsPendingStep() throws {
        let stage = try makeStage()
        defer { stage.container.shutdown() }
        let settings = stage.container.coordinators.streamSettings

        stage.store.performQuickSettings(.updateDebounced { $0.bitrate = .mbps50 })
        settings.clearLiveSessionOverrides(for: "another-pc")
        XCTAssertTrue(stage.store.quickSettingsDebouncePending, "another PC's session ending is not this stream's")
        XCTAssertTrue(stage.ticker.running)
        stage.ticker.fire()
        XCTAssertEqual(stage.bitrate, .mbps50)

        stage.store.performQuickSettings(.updateDebounced { $0.bitrate = .mbps35 })
        settings.clearLiveSessionOverrides(for: "pc-debounce")
        XCTAssertFalse(stage.store.quickSettingsDebouncePending, "the active stream's own session ending drops its step")
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.bitrate, .auto, "and its live overrides with it")
    }

    func testAStepWithNoStreamLeftToApplyToIsDroppedWithTheOverrides() throws {
        let stage = try makeStage()
        defer { stage.container.shutdown() }

        stage.store.performQuickSettings(.updateDebounced { $0.bitrate = .mbps50 })
        stage.container.network.moonlight.activeVideoHostId = nil
        stage.container.coordinators.streamSettings.clearLiveSessionOverrides(for: "pc-debounce")
        XCTAssertFalse(stage.store.quickSettingsDebouncePending)
        XCTAssertFalse(stage.ticker.running)
    }

    func testThePendingFactIsObserved() throws {
        let stage = try makeStage()
        defer { stage.container.shutdown() }

        let invalidated = AtomicBool(false)
        withObservationTracking {
            _ = stage.store.quickSettingsDebouncePending
        } onChange: {
            invalidated.set(true)
        }
        stage.store.performQuickSettings(.updateDebounced { $0.bitrate = .mbps50 })
        XCTAssertTrue(invalidated.get(), "a view that reads the pending fact must be told when a step is scheduled")
    }
}
