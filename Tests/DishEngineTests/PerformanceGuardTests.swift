// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController
import Observation
import XCTest
@testable import DishEngine

/// Deterministic performance, reactivity-isolation, and teardown-latency guards
/// matching Dish's iOS performance laws.
@MainActor
final class PerformanceGuardTests: XCTestCase {

    func testRttTicksDoNotInvalidateStructuralFactsOrSceneObservers() async throws {
        let fixture = try SatelliteModelFixture(self)
        defer { fixture.satellite.stop() }
        let connected = await fixture.connectPaired()
        XCTAssertTrue(connected)
        let conn = try XCTUnwrap(fixture.network.wifi.get(fixture.serverId))
        fixture.container.openGamepad()

        let structuralInvalidated = AtomicBool(false)
        let leafInvalidated = AtomicBool(false)

        withObservationTracking {
            _ = fixture.container.connectionsStore.liveSessionsWithoutLatency
            _ = fixture.container.connectionsStore.connectionsFacts
            _ = fixture.container.controllersStore.controllersFacts
            _ = fixture.container.playStore.playFacts
            _ = fixture.container.connectionsStore.hasLiveSession
            _ = fixture.container.connectionsStore.connectionsBadgeCount
            _ = fixture.container.connectionsStore.hasTroubledSession
        } onChange: {
            structuralInvalidated.set(true)
        }

        withObservationTracking {
            _ = fixture.container.connectionsStore.liveLatencyMs(for: fixture.serverId)
        } onChange: {
            leafInvalidated.set(true)
        }

        conn.telemetry.update(3.5)
        conn.telemetry.update(4.8)

        XCTAssertFalse(structuralInvalidated.get(), "1 Hz RTT ticks must never invalidate structural facts or scene/play observers")
        XCTAssertTrue(leafInvalidated.get(), "leaf telemetry observer must still receive RTT updates")
        XCTAssertEqual(fixture.container.connectionsStore.liveLatencyMs(for: fixture.serverId), 5)
    }

    func testAMoonlightEventDoesNotInvalidateThePairingSheetTheRootsFollow() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        defer { container.shutdown() }

        let sheetInvalidated = AtomicBool(false)
        let moonlightInvalidated = AtomicBool(false)
        withObservationTracking {
            _ = container.connectionsStore.activePairingSheetId
            _ = container.connectionsStore.openPairing
        } onChange: {
            sheetInvalidated.set(true)
        }
        withObservationTracking {
            _ = container.connectionsStore.moonlightFacts
        } onChange: {
            moonlightInvalidated.set(true)
        }

        container.network.moonlight.onEvent?(.noHostAnswered(address: "192.0.2.77"))

        XCTAssertEqual(container.connectionsStore.moonlightFacts.lastEvent, .noHostAnswered(address: "192.0.2.77"))
        XCTAssertTrue(moonlightInvalidated.get(), "the Moonlight facts must still follow the event")
        XCTAssertFalse(sheetInvalidated.get(), "a Moonlight event that opens no pairing must never invalidate the pairing sheet's readers")
    }

    /// A second pad that is gone while the first failure still stands
    /// changes whose run the card shows and nothing else.
    func testASecondFailedApplyForAnotherPadIsPublishedThoughItsProgressIsTheSame() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        defer { container.shutdown() }
        let first = container.poolSatellite("apply-first").id
        let second = container.poolSatellite("apply-second").id

        container.controllersStore.bind(slotId: "ghost-1", to: first)
        XCTAssertEqual(
            container.controllersStore.controllersFacts.apply,
            ApplyFact(slotId: "ghost-1", connectionId: first, progress: .failed(.padGone))
        )
        let applyInvalidated = AtomicBool(false)
        withObservationTracking {
            _ = container.controllersStore.controllersFacts.apply
        } onChange: {
            applyInvalidated.set(true)
        }

        container.controllersStore.bind(slotId: "ghost-2", to: second)

        XCTAssertEqual(
            container.controllersStore.controllersFacts.apply,
            ApplyFact(slotId: "ghost-2", connectionId: second, progress: .failed(.padGone))
        )
        XCTAssertTrue(applyInvalidated.get(), "the card must learn that the failure it shows is another pad's")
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

    func testOpeningSwitchingAndClosingPlayDoNotInvalidateTheTabRootsSessionFacts() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        defer { container.shutdown() }
        container.poolSatellite("tab-root").setSessionState(.live)

        let tabRootInvalidated = AtomicBool(false)
        let boundControllerInvalidated = AtomicBool(false)
        withObservationTracking {
            _ = container.connectionsStore.hasLiveSession
            _ = container.connectionsStore.connectionsBadgeCount
            _ = container.connectionsStore.hasTroubledSession
        } onChange: {
            tabRootInvalidated.set(true)
        }
        withObservationTracking {
            _ = container.connectionsStore.hasLiveBoundController
        } onChange: {
            boundControllerInvalidated.set(true)
        }

        container.playStore.openPlay(.gamepad)
        container.playStore.openPlay(.touchpad)
        container.playStore.closePlay()

        XCTAssertFalse(
            tabRootInvalidated.get(),
            "opening, switching or closing a play screen must never invalidate the facts the tab root reads"
        )
        XCTAssertTrue(boundControllerInvalidated.get(), "the bound-controller fact must still follow the play screen")
    }

    func testUnchangedBatteryPollDoesNotInvalidateSlotsOrRouting() throws {
        let controller = GCController.withExtendedGamepad()
        let input = GameControllerInput(connected: [controller], center: NotificationCenter(), batteryTicker: ManualTicker())
        let slotId = try XCTUnwrap(input.slots.first?.id)
        let initial = BatteryReading(level: 80, state: .discharging)
        input.forwardBattery(deviceId: slotId, pad: initial, poll: .steady)

        let unchangedInvalidated = AtomicBool(false)
        withObservationTracking {
            _ = input.slots
        } onChange: {
            unchangedInvalidated.set(true)
        }
        input.forwardBattery(deviceId: slotId, pad: initial, poll: .steady)
        XCTAssertFalse(unchangedInvalidated.get(), "unchanged 30 s battery poll must not mutate slots or rebuild routing")

        let changedInvalidated = AtomicBool(false)
        withObservationTracking {
            _ = input.slots
        } onChange: {
            changedInvalidated.set(true)
        }
        input.forwardBattery(deviceId: slotId, pad: BatteryReading(level: 79, state: .discharging), poll: .steady)
        XCTAssertTrue(changedInvalidated.get(), "a genuine battery change must still publish to slots")
    }

    func testSatelliteClientCloseSocketCompletesUnderFiftyMilliseconds() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        client.startReceiveLoop()
        Thread.sleep(forTimeInterval: 0.025)

        let started = ContinuousClock.now
        client.closeSocket()
        let elapsed = ContinuousClock.now - started
        XCTAssertLessThan(
            elapsed,
            .milliseconds(50),
            "wake-pipe closeSocket must wake poll immediately instead of blocking 500 ms on SO_RCVTIMEO"
        )
    }

    func testConnectionHubSummaryIsO1AndDoesNotObserveLatency() throws {
        let defaults = try TestDefaults.fresh(self)
        let stack = TestNetwork.stack(defaults: defaults, lan: [])
        for index in 0 ..< 100 {
            stack.wifi.store.remember(DiscoveredServer(
                name: "PC-\(index)",
                ip: "10.0.0.\((index % 250) + 1)",
                udpPort: 9999,
                pairPort: 9998,
                httpPort: 9998,
                machineId: "mid-\(index)"
            ))
        }
        stack.wifi.refreshRemembered()
        let targetId = "mid:mid-50"
        let conn = stack.wifi.pooledConnection(for: DiscoveredServer(
            name: "PC-50",
            ip: "10.0.0.51",
            udpPort: 9999,
            pairPort: 9998,
            httpPort: 9998,
            machineId: "mid-50"
        ))

        let summaryInvalidated = AtomicBool(false)
        withObservationTracking {
            _ = stack.hub.summary(targetId)
        } onChange: {
            summaryInvalidated.set(true)
        }
        conn.telemetry.update(6.4)
        XCTAssertFalse(summaryInvalidated.get(), "default summary(_:) must not subscribe to 1 Hz latency telemetry")

        let started = ContinuousClock.now
        var hits = 0
        for _ in 0 ..< 1000 where stack.hub.summary(targetId)?.id == targetId {
            hits += 1
        }
        let elapsed = ContinuousClock.now - started
        XCTAssertEqual(hits, 1000)
        XCTAssertLessThan(elapsed, .milliseconds(150), "O(1) single-host summary(_:) must not rebuild and sort all 100 hosts")
    }

    func testPadArrangeStoreSkipsUnchangedLayoutPersistence() throws {
        let defaults = try TestDefaults.fresh(self)
        let store = PadArrangeStore(defaults: defaults)
        store.update(skin: .xbox, orientation: .landscape, cluster: .leftStick) { _ in }
        XCTAssertNil(defaults.data(forKey: "pad_arrange_layouts_v1"), "unchanged layout must not encode or write UserDefaults")

        store.update(skin: .xbox, orientation: .landscape, cluster: .leftStick) { $0.offsetX = 24 }
        XCTAssertNotNil(defaults.data(forKey: "pad_arrange_layouts_v1"))
    }

    func testScreenMediaClientStopAsyncReturnsImmediatelyOnMainActor() throws {
        let client = try XCTUnwrap(ScreenMediaClient(pairingKey: Data(repeating: 0x33, count: 32)))
        let stream = ScreenStreamDto(
            id: 77,
            port: 9880,
            salt: String(repeating: "aa", count: 16),
            viewerTag: client.expectedViewerTag,
            aead: MediaAead.chacha20Poly1305.rawValue,
            video: ScreenStreamVideoDto(codec: "hevc", width: 1920, height: 1080, fps: 60),
            reportEveryFrames: 1
        )
        XCTAssertTrue(client.openStream(
            hostIP: "127.0.0.1",
            stream: stream,
            videoEnabled: true,
            audioEnabled: false,
            enableAudioHardware: false,
            customVideoSink: { _ in nil }
        ))
        let started = ContinuousClock.now
        client.stopAsync()
        let elapsed = ContinuousClock.now - started
        XCTAssertLessThan(elapsed, .milliseconds(50), "stopAsync() must never block @MainActor waiting on media/audio join")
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
}
