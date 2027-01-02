// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation
import XCTest
@testable import DishEngine

/// A stepped setting waits for the debounce: one wait however fast the steps
/// come, and nothing left pending by a reset, a flush or a stream that ended.
@MainActor
final class StreamSettingsCoordinatorDebounceTests: XCTestCase {

    private static let pc = StreamSettingsStage.pc
    private static let game = StreamSettingsStage.game

    func testASteppedSettingIsPendingUntilTheTickerFires() throws {
        let stage = try StreamSettingsStage.make(self)
        XCTAssertFalse(stage.pending)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        XCTAssertTrue(stage.pending)
        XCTAssertEqual(stage.ticker.starts, [StreamSettingsCoordinator.liveDebounceSeconds])
        XCTAssertEqual(stage.resolved.bitrate, .auto, "a stepped setting is not applied before the ticker fires")

        stage.ticker.fire()
        XCTAssertFalse(stage.pending, "nothing is pending once the ticker has fired")
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.resolved.bitrate, .mbps50)
    }

    func testRapidStepsAreOneWaitAndTheLastOneIsApplied() throws {
        let stage = try StreamSettingsStage.make(self)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps35 })
        XCTAssertFalse(stage.settings.layers.hasLive(for: Self.pc))
        stage.ticker.fire()

        XCTAssertEqual(stage.resolved.bitrate, .mbps35)
    }

    func testACancelDropsThePendingStepAndAFlushAppliesIt() throws {
        let stage = try StreamSettingsStage.make(self)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps35 })
        stage.settings.perform(.cancelDebounced)
        XCTAssertFalse(stage.pending)
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.resolved.bitrate, .auto)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps20 })
        stage.settings.perform(.flushDebounced)
        XCTAssertFalse(stage.pending)
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.resolved.bitrate, .mbps20)

        stage.settings.scheduleDebouncedQuickSettings { $0.bitrate = .mbps10 }
        stage.settings.cancelDebouncedQuickSettings()
        stage.settings.flushDebouncedQuickSettings()
        XCTAssertEqual(stage.resolved.bitrate, .mbps20, "a flush with nothing pending applies nothing")
    }

    /// The sequence that left the Apple TV drawer stale: a step the ticker
    /// applied, then "Reset video to default". Nothing may be pending after
    /// either, or the drawer keeps the value that was reset.
    func testResetVideoAfterAnAppliedStepClearsTheOverrideAndLeavesNothingPending() throws {
        let stage = try StreamSettingsStage.make(self)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        stage.ticker.fire()
        XCTAssertTrue(stage.settings.layers.hasLive(.video, for: Self.pc))
        XCTAssertFalse(stage.pending)

        stage.settings.perform(.resetVideo)
        XCTAssertEqual(stage.resolved.bitrate, .auto)
        XCTAssertFalse(stage.settings.layers.hasLive(.video, for: Self.pc))
        XCTAssertFalse(stage.pending)
    }

    func testResetVideoDropsAStepThatIsStillPending() throws {
        let stage = try StreamSettingsStage.make(self)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        stage.settings.resetActiveVideoQuickSettings()
        XCTAssertFalse(stage.pending)
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.resolved.bitrate, .auto)
    }

    /// A pending step is the active stream's: clearing what another PC's
    /// session left behind does not drop it.
    func testClearingAnotherPCsLiveOverridesLeavesTheActiveStreamsPendingStep() throws {
        let stage = try StreamSettingsStage.make(self)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        stage.settings.clearLiveSessionOverrides(for: "another-pc")
        XCTAssertTrue(stage.pending, "another PC's session ending is not this stream's")
        XCTAssertTrue(stage.ticker.running)
        stage.ticker.fire()
        XCTAssertEqual(stage.resolved.bitrate, .mbps50)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps35 })
        stage.settings.clearLiveSessionOverrides(for: Self.pc)
        XCTAssertFalse(stage.pending, "the active stream's own session ending drops its step")
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.resolved.bitrate, .auto, "and its live overrides with it")
    }

    func testAStepWithNoStreamLeftToApplyToIsDroppedWithTheOverrides() throws {
        let stage = try StreamSettingsStage.make(self)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        stage.network.moonlight.activeVideoHostId = nil
        stage.settings.clearLiveSessionOverrides(for: Self.pc)
        XCTAssertFalse(stage.pending)
        XCTAssertFalse(stage.ticker.running)
    }

    func testThePendingFactIsObserved() throws {
        let stage = try StreamSettingsStage.make(self)

        let invalidated = AtomicBool(false)
        withObservationTracking {
            _ = stage.settings.quickSettingsDebouncePending.state
        } onChange: {
            invalidated.set(true)
        }
        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        XCTAssertTrue(invalidated.get(), "a view that reads the pending fact must be told when a step is scheduled")
    }
}
