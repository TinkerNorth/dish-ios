// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import GameController
import XCTest
@testable import DishEngine

/// The pure halves of the feedback actuation: how long a rumble packet runs
/// the motors, which player index a LED pattern lights, and how a zone
/// array fills the framework's positional structs.
final class FeedbackActuationTests: XCTestCase {

    func testARumblePacketNeverRunsPastTheCap() {
        XCTAssertEqual(RumbleActuator.holdSeconds(durationMs: 300), 0.3)
        XCTAssertEqual(RumbleActuator.holdSeconds(durationMs: 1500), 1.5)
        XCTAssertEqual(RumbleActuator.holdSeconds(durationMs: 5000), 1.5, "a dead host cannot leave the motors running")
    }

    func testAContinuousPacketHoldsForTheCap() {
        XCTAssertEqual(RumbleActuator.holdSeconds(durationMs: 0), 1.5)
    }

    @MainActor
    func testPlayersOneToFourLightTheirIndexAndAnythingElseClears() {
        XCTAssertEqual(GameControllerInput.playerIndex(for: 1), .index1)
        XCTAssertEqual(GameControllerInput.playerIndex(for: 2), .index2)
        XCTAssertEqual(GameControllerInput.playerIndex(for: 3), .index3)
        XCTAssertEqual(GameControllerInput.playerIndex(for: 4), .index4)
        XCTAssertEqual(GameControllerInput.playerIndex(for: 0), .indexUnset)
        XCTAssertEqual(GameControllerInput.playerIndex(for: 9), .indexUnset)
    }

    @MainActor
    func testPositionalStructsTakeTenZonesAndLeaveTheRestAtZero() {
        var zones = [Float](repeating: 0, count: 10)
        zones[0] = 0.25
        zones[9] = 1
        let strengths = GameControllerInput.positionalStrengths(zones)
        XCTAssertEqual(strengths.values.0, 0.25)
        XCTAssertEqual(strengths.values.9, 1)
        XCTAssertEqual(strengths.values.4, 0)
        let amplitudes = GameControllerInput.positionalAmplitudes([0.5])
        XCTAssertEqual(amplitudes.values.0, 0.5)
        XCTAssertEqual(amplitudes.values.1, 0)
    }

    /// Persistent `CHHapticAdvancedPatternPlayer` reuse: same hold duration
    /// updates intensity via `sendParameters` even as magnitude sweeps; only a
    /// missing player or changed duration rebuilds; zero stops playback.
    func testAMotorReusesItsAdvancedPlayerAcrossIntensityChanges() {
        let half = Float(30000) / 65535.0
        let higher = Float(30001) / 65535.0
        XCTAssertEqual(motorStep(playerDuration: 0.5, magnitude: 30000, duration: 0.5), .update(intensity: half))
        XCTAssertEqual(motorStep(playerDuration: 0.5, magnitude: 30001, duration: 0.5), .update(intensity: higher))
        XCTAssertEqual(motorStep(playerDuration: 0.5, magnitude: 30000, duration: 1.5), .rebuild(duration: 1.5, intensity: half))
        XCTAssertEqual(motorStep(playerDuration: nil, magnitude: 30000, duration: 0.5), .rebuild(duration: 0.5, intensity: half))
        XCTAssertEqual(motorStep(playerDuration: 0.5, magnitude: 0, duration: 0.5), .stop)
        XCTAssertEqual(motorStep(playerDuration: nil, magnitude: 0, duration: 0.5), .stop)
    }

    /// A finite rumble pulse that expires naturally (via completionHandler or
    /// wall-clock deadline) or was stopped must rewind AND restart playback,
    /// whereas an active mid-pulse update only rewinds its offset.
    func testPlaybackRestartRestartsAfterCompletionDeadlineOrStop() {
        let expiry: UInt64 = 1_500_000_000
        XCTAssertEqual(
            playbackRestartAction(wasPlaying: true, completed: false, nowNs: 500_000_000, expiresAtNs: expiry),
            .seekOnly,
            "mid-pulse active player rewinds without stop/start"
        )
        XCTAssertEqual(
            playbackRestartAction(wasPlaying: true, completed: true, nowNs: 500_000_000, expiresAtNs: expiry),
            .seekAndStart,
            "naturally completed finite pulse must restart playback"
        )
        XCTAssertEqual(
            playbackRestartAction(wasPlaying: true, completed: false, nowNs: expiry, expiresAtNs: expiry),
            .seekAndStart,
            "expired deadline must restart playback even before completionHandler fires"
        )
        XCTAssertEqual(
            playbackRestartAction(wasPlaying: true, completed: false, nowNs: expiry - 5_000_000, expiresAtNs: expiry),
            .seekAndStart,
            "within safety margin of expiry must restart playback"
        )
        XCTAssertEqual(
            playbackRestartAction(wasPlaying: false, completed: false, nowNs: 500_000_000, expiresAtNs: expiry),
            .seekAndStart,
            "stopped player must seek(0) and start"
        )
    }
}
