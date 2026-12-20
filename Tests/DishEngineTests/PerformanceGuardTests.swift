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
        fixture.model.openGamepad()

        let structuralInvalidated = AtomicBool(false)
        let leafInvalidated = AtomicBool(false)

        withObservationTracking {
            _ = fixture.model.liveSessionsWithoutLatency
            _ = fixture.model.connectionsFacts
            _ = fixture.model.controllersFacts
            _ = fixture.model.playFacts
            _ = fixture.model.hasLiveSession
            _ = fixture.model.connectionsBadgeCount
            _ = fixture.model.hasTroubledSession
        } onChange: {
            structuralInvalidated.set(true)
        }

        withObservationTracking {
            _ = fixture.model.liveLatencyMs(for: fixture.serverId)
        } onChange: {
            leafInvalidated.set(true)
        }

        conn.telemetry.update(3.5)
        conn.telemetry.update(4.8)

        XCTAssertFalse(structuralInvalidated.get(), "1 Hz RTT ticks must never invalidate structural facts or scene/play observers")
        XCTAssertTrue(leafInvalidated.get(), "leaf telemetry observer must still receive RTT updates")
        XCTAssertEqual(fixture.model.liveLatencyMs(for: fixture.serverId), 5)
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
}
