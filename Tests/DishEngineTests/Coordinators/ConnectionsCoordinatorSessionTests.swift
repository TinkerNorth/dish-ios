// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// The session the accessory shows: none while nothing is up, the live
/// satellite with its pads and its latency once one is, stopped responding
/// when its acks falter, and Reconnect bringing it back.
@MainActor
final class ConnectionsCoordinatorSessionTests: XCTestCase {

    private var fixture: SatelliteModelFixture!

    override func setUp() async throws {
        fixture = try SatelliteModelFixture(self)
    }

    override func tearDown() async throws {
        fixture?.tearDown()
        fixture = nil
    }

    func testNoSessionWhileNothingIsUp() {
        XCTAssertNil(fixture.container.shellFacts.session)
    }

    func testALiveSatelliteStreamsWithItsPadsAndTheLatencyOffItsWindow() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        fixture.container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        let measured = await fixture.waitUntil(timeout: 8) { self.fixture.container.shellFacts.session?.latencyMs != nil }
        XCTAssertTrue(measured, "the window seeds from the heartbeat acks")
        let session = fixture.container.shellFacts.session
        XCTAssertEqual(session?.pcName, "Den PC")
        XCTAssertEqual(session?.pads, 1)
        XCTAssertEqual(session?.phase, .streaming)
    }

    func testFalteringAcksReadAsStoppedResponding() async throws {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        let conn = try XCTUnwrap(fixture.network.wifi.get(fixture.serverId))
        try XCTUnwrap(conn.client).missedAcks.store(ProtocolConstants.heartbeatMissNotResponding, ordering: .releasing)
        conn.aliveTick()
        XCTAssertEqual(fixture.container.shellFacts.session?.phase, .stoppedResponding)
    }

    func testReconnectClosesAFalteringSessionAndOpensItAgain() async throws {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        let conn = try XCTUnwrap(fixture.network.wifi.get(fixture.serverId))
        let first = try XCTUnwrap(conn.client)
        first.missedAcks.store(ProtocolConstants.heartbeatMissNotResponding, ordering: .releasing)
        conn.aliveTick()
        fixture.container.connectionsStore.reconnectAllFailed()
        let again = await fixture.waitUntil { conn.state == .live && conn.client !== first }
        XCTAssertTrue(again, "a fresh session on a fresh client")
        XCTAssertEqual(fixture.satellite.sessionPuts.count, 2)
    }

    /// A PC the person reaches for, with a pad bound to it, is the
    /// accessory's reconnecting until its session is up.
    func testReachingForAPCWithPadsBoundShowsAsReconnecting() async {
        fixture.prePair()
        fixture.container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        XCTAssertEqual(fixture.container.connectionsStore.sessionFacts.session?.phase, .reconnecting)
        XCTAssertEqual(fixture.container.connectionsStore.sessionFacts.session?.pcName, "Den PC")
        XCTAssertEqual(fixture.container.connectionsStore.sessionFacts.session?.pads, 1)
        XCTAssertNil(fixture.container.connectionsStore.sessionFacts.session?.latencyMs)
        let streaming = await fixture.waitUntil { self.fixture.container.connectionsStore.sessionFacts.session?.phase == .streaming }
        XCTAssertTrue(streaming)
    }

    /// The foreground's silent sweep reaches for the same PC and shows no
    /// accessory: only the person's own reach does.
    func testASilentReconnectIsNotTheAccessorys() async {
        fixture.container.onboarding.markLocalNetworkPrimed()
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        fixture.container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        let settled = await fixture.waitUntil { self.fixture.container.reaching.state.isEmpty }
        XCTAssertTrue(settled, "the reach is forgotten once the link settled")
        fixture.container.enteredBackground()
        XCTAssertNil(fixture.container.connectionsStore.sessionFacts.session)
        fixture.container.enteredForeground()
        XCTAssertEqual(fixture.network.wifi.get(fixture.serverId)?.state, .linking, "the sweep reaches for the PC")
        XCTAssertNil(fixture.container.connectionsStore.sessionFacts.session, "a silent reach shows no accessory")
        let back = await fixture.waitUntil { self.fixture.container.connectionsStore.sessionFacts.session?.phase == .streaming }
        XCTAssertTrue(back)
    }

    /// With no session up, the accessory carries a bound PC's failure to
    /// every tab with Reconnect, which reaches again and says so.
    func testTheAccessoryCarriesABoundPCsFailure() async throws {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        fixture.container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        let applied = await fixture.waitUntil { self.fixture.container.bindingProgress == .done }
        XCTAssertTrue(applied)
        let conn = try XCTUnwrap(fixture.network.wifi.get(fixture.serverId))
        try XCTUnwrap(conn.client).sessionCloseReason.store(Int(CloseReason.replaced.rawValue), ordering: .releasing)
        conn.aliveTick()
        XCTAssertEqual(fixture.container.connectionsStore.sessionFacts.session?.phase, .failed(.sessionReplaced))
        XCTAssertEqual(fixture.container.connectionsStore.sessionFacts.session?.pcName, "Den PC")
        XCTAssertEqual(fixture.container.connectionsStore.sessionFacts.session?.id, fixture.serverId)
        fixture.container.connectionsStore.reconnectAllFailed()
        XCTAssertEqual(
            fixture.container.connectionsStore.sessionFacts.session?.phase,
            .reconnecting,
            "Reconnect reaches for it and says so"
        )
        let back = await fixture.waitUntil { self.fixture.container.connectionsStore.sessionFacts.session?.phase == .streaming }
        XCTAssertTrue(back)
    }

    func testTheBackgroundClosesEverySessionAndTheForegroundReachesForThem() async {
        fixture.container.onboarding.markLocalNetworkPrimed()
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        fixture.container.enteredBackground()
        XCTAssertNil(fixture.container.shellFacts.session)
        fixture.container.enteredForeground()
        let back = await fixture.waitUntil { self.fixture.container.shellFacts.session != nil }
        XCTAssertTrue(back)
    }

    func testEachLinkStateHasItsPhaseAndHealth() {
        XCTAssertEqual(sessionPhase(.connected), .streaming)
        XCTAssertEqual(sessionPhase(.unstable), .stoppedResponding)
        XCTAssertEqual(
            sessionPhase(.unstable, notice: .dataPathBlocked),
            .failed(.dataPathBlocked),
            "a faltering session words what explains it"
        )
        XCTAssertEqual(
            sessionPhase(.connected, notice: .dataPathBlocked),
            .streaming,
            "an answering session is streaming whatever it left before"
        )
        XCTAssertEqual(linkHealth(.connected), .online)
        XCTAssertEqual(linkHealth(.unstable), .lost, "a PC that stopped responding reads lost on its rows (D4)")
        XCTAssertEqual(linkHealth(.connecting), .connecting)
        XCTAssertEqual(linkHealth(.saved), .lost)
        XCTAssertTrue(sessionIsUp(.unstable))
        XCTAssertFalse(sessionIsUp(.connecting))
    }
}
