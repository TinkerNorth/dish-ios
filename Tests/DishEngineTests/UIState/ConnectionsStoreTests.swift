// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation
import XCTest
@testable import DishEngine

/// The connections store as the views read it: a slice is told of its own
/// changes and of no other's, and an intent reaches the coordinator that
/// owns it.
@MainActor
final class ConnectionsStoreTests: XCTestCase {

    func testRttTicksDoNotInvalidateStructuralFactsOrSceneObservers() async throws {
        let fixture = try SatelliteModelFixture(self)
        defer { fixture.satellite.stop() }
        let connected = await fixture.connectPaired()
        XCTAssertTrue(connected)
        let conn = try XCTUnwrap(fixture.network.wifi.get(fixture.serverId))
        fixture.container.openGamepad()

        let structuralInvalidated = Locked(false)
        let leafInvalidated = Locked(false)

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

        let sheetInvalidated = Locked(false)
        let moonlightInvalidated = Locked(false)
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

    func testOpeningSwitchingAndClosingPlayDoNotInvalidateTheTabRootsSessionFacts() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        container.poolSatellite("tab-root").setSessionState(.live)

        let tabRootInvalidated = Locked(false)
        let boundControllerInvalidated = Locked(false)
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

    func testCopyAddressCopiesWhereThePCIsReachedAndAnUnknownPCCopiesNothing() throws {
        let pasteboard = RecordedPasteboard()
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self), pasteboard: pasteboard)
        let pc = container.poolSatellite("pc-copy")
        let address = try XCTUnwrap(container.connectionsStore.connectionAddressInfo(id: pc.id)).address
        XCTAssertFalse(address.isEmpty)

        container.connectionsStore.copyConnectionAddress("no-such-pc")
        XCTAssertEqual(pasteboard.copies, [], "a PC with no known address copies nothing")

        container.connectionsStore.copyConnectionAddress(pc.id)
        XCTAssertEqual(pasteboard.copies, [address])
    }

    func testStoreForwardsConnectionDiscoveryPairingAndCustomIntents() async throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        let store = container.connectionsStore
        let pc = container.poolSatellite("fwd")

        XCTAssertEqual(store.pairedConnectionsWithoutLatency.map(\.id), [pc.id])
        XCTAssertEqual(store.sessionFacts.sessions.count, store.liveSessionsWithoutLatency.count)
        XCTAssertFalse(store.canScanLocalNetwork)
        XCTAssertNotNil(store.clockNow as Date?)
        XCTAssertNil(store.openMoonlightPairing)
        XCTAssertNil(store.activePairing(for: pc.id))
        XCTAssertEqual(store.wakingPcIds, [])
        XCTAssertFalse(store.pcHasLearnedMac(for: pc.id))
        XCTAssertEqual(store.pcPowerFacts(for: pc.id).hasLearnedMac, false)
        XCTAssertEqual(store.deduplicatedDiscoveredHosts(), [])

        store.connect(pc.id)
        store.reconnect(pc.id)
        store.reconnectSession(pc.id)
        store.reconnectAllFailed()
        store.disconnect(pc.id)
        XCTAssertEqual(store.disconnectAllSessions(), 0)
        store.primeLocalNetwork()
        store.startScan()
        await store.refreshConnections()
        store.setDimCoverActive(true)
        store.setPlayCoverActive(true)
        store.pageAppeared(.connections)
        store.pageDisappeared(.connections)
        store.wakePc(pc.id)
        store.cancelWake(pc.id)
        store.wakeAndPlay(pcId: pc.id, appId: "elden")
        store.sleepPc(pc.id)
    }

    func testStoreForwardsPairingCustomAddressAndMoonlightIntents() async throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        let store = container.connectionsStore
        let pc = container.poolSatellite("addr")

        store.beginPairing(serverId: pc.id)
        store.submitPin(pc.id, pin: "123456")
        store.newCode(pc.id)
        store.renameThisIPhone(pc.id, to: "Phone")
        store.cancelPairing(pc.id)

        XCTAssertFalse(store.addByAddress("bad host"))
        XCTAssertFalse(store.connectCustomMoonlight("bad host"))
        XCTAssertFalse(store.probeAndConnectHost(address: "bad host"))
        _ = await store.probeAndConnectHost("bad host", udpPort: "", forcedProtocol: nil)
        store.cancelCustomConnection()
        _ = store.updateConnectionAddress(id: pc.id, address: "192.0.2.50")

        store.performMoonlight(.retry, hostId: "moonlight:missing")
        store.pickMoonlightApp("moonlight:missing", appId: "1")
        store.cancelMoonlightPairing("moonlight:missing")
        store.newMoonlightCode("moonlight:missing")
        store.forget(pc.id)
        XCTAssertEqual(store.pairedConnectionsWithoutLatency, [])
    }
}
