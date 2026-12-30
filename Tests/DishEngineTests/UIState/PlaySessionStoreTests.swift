// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation
import Synchronization
import XCTest
@testable import DishEngine

/// The play store as the views read it: each slice is told of its own
/// changes and of no other's, and each intent reaches its coordinator.
@MainActor
final class PlaySessionStoreTests: XCTestCase {

    func testActivePictureFactsDoesNotObservePlayOverlayMutations() throws {
        let defaults = try TestDefaults.fresh(self)
        let container = makeCoordinatorTestContainer(defaults: defaults)
        defer { container.shutdown() }

        let invalidated = Mutex(false)
        withObservationTracking {
            _ = container.playStore.activePictureFacts
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        container.playStore.performOverlay(.summon(initialFocus: nil))
        XCTAssertFalse(
            invalidated.withLock { $0 },
            "activePictureFacts must stay isolated from PlayOverlayController mutations"
        )
    }

    func testAimingThePhoneAtAPadIsPublishedToWhatReadsTheAim() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        defer { container.shutdown() }
        let surface = container.coordinators.surface.facts
        let pad = SatelliteModelFixture.pad.id
        let aimInvalidated = AtomicBool(false)
        withObservationTracking {
            _ = surface.phoneSurface(on: pad)
        } onChange: {
            aimInvalidated.set(true)
        }

        container.playStore.aimPlay(at: pad)

        XCTAssertTrue(aimInvalidated.get(), "where the phone is aimed is a fact the controller rows read")
        container.playStore.openPlay(.touchpad)
        XCTAssertEqual(surface.phoneSurface(on: pad), .touchpad)
        XCTAssertNil(surface.phoneSurface(on: onScreenSlotId))
    }

    func testTwoHzTelemetryTicksDoNotInvalidateThePlaySlices() async throws {
        let fixture = try SatelliteModelFixture(self)
        defer { fixture.tearDown() }
        fixture.satellite.screenSupported = true
        fixture.satellite.soundSupported = true
        fixture.satellite.allowScreen = true
        fixture.container.screen.enableAudioHardware = false
        let connected = await fixture.connectPaired()
        XCTAssertTrue(connected)

        // Establish initial picture-present coarse state first.
        fixture.container.screen.applyIncomingStats(
            ScreenStreamStats(width: 1920, height: 1080, fps: 60, latencyMs: 12, hasPicture: true),
            for: fixture.serverId
        )

        let playFactsInvalidated = AtomicBool(false)
        let leafInvalidated = AtomicBool(false)
        let playStore = fixture.container.playStore
        withObservationTracking {
            _ = (playStore.homePlayCardsFacts, playStore.activePictureFacts, playStore.playOverlayFacts)
        } onChange: {
            playFactsInvalidated.set(true)
        }
        withObservationTracking {
            _ = fixture.container.playStore.livePictureTelemetry(for: fixture.serverId)
        } onChange: {
            leafInvalidated.set(true)
        }

        // Steady-state 2 Hz numeric telemetry tick (same coarse hasPicture/stalled/videoBlocked).
        fixture.container.screen.lastTelemetryPublishAt[fixture.serverId] = Date.distantPast
        fixture.container.screen.applyIncomingStats(
            ScreenStreamStats(
                width: 1920,
                height: 1080,
                fps: 59,
                latencyMs: 15,
                rttMs: 2,
                decodeMs: 3,
                bitsPerSecond: 24_500_000,
                lossPercent: 0.1,
                codec: "HEVC",
                captureStrategy: "Virtual",
                hasPicture: true
            ),
            for: fixture.serverId
        )

        XCTAssertFalse(playFactsInvalidated.get(), "2 Hz numeric telemetry ticks must never invalidate the Play slices or PlayCover")
        XCTAssertTrue(leafInvalidated.get(), "leaf Telemetry HUD observer must receive 2 Hz updates")
        XCTAssertEqual(fixture.container.playStore.livePictureTelemetry(for: fixture.serverId).fps, 59)
    }

    func testEveryStoreThatFrontsAPageReportsItsAppearanceAndItsLeaving() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        let discovery = container.coordinators.discovery
        XCTAssertEqual(discovery.visiblePages, [])

        container.connectionsStore.pageAppeared(.connections)
        container.playStore.pageAppeared(.play)
        container.settingsStore.pageAppeared(.support)
        container.diagnosticsStore.pageAppeared(.diagnostics)
        XCTAssertEqual(discovery.visiblePages, [.connections, .play, .support, .diagnostics])

        container.connectionsStore.pageDisappeared(.connections)
        container.playStore.pageDisappeared(.play)
        container.settingsStore.pageDisappeared(.support)
        container.diagnosticsStore.pageDisappeared(.diagnostics)
        XCTAssertEqual(discovery.visiblePages, [])
    }
}
