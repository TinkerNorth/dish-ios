// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// The low-power countdown through the model: armed exactly while the
/// screen is held (a session streaming with an active binding and Keep
/// screen on) and the dim is not up, at the delay Settings keeps, reset by
/// a touch, and rested by Never, the dim, a session that falters, a pad that
/// is unbound or away, Keep screen on turned off, or the session ending.
@MainActor
final class AppLifecycleCoordinatorLowPowerTests: XCTestCase {

    private var fixture: SatelliteModelFixture!

    override func setUp() async throws {
        fixture = try SatelliteModelFixture(self)
    }

    override func tearDown() async throws {
        fixture?.tearDown()
        fixture = nil
    }

    private var container: AppContainer {
        fixture.container
    }

    private var ticker: ManualTicker {
        fixture.lowPowerTicker
    }

    func testTheWatchArmsOnceASessionStreamsWithAPadBoundAndTheShellAllowsTheDim() async {
        container.settingsStore.setDimAllowed(true)
        XCTAssertFalse(ticker.running, "nothing streams yet")
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        XCTAssertFalse(ticker.running, "a session with no pad bound saves nothing")
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        let armed = await fixture.waitUntil { self.ticker.running }
        XCTAssertTrue(armed, "a pad streams, so the count runs")
        for _ in 0 ..< 15 {
            ticker.fire()
        }
        XCTAssertEqual(container.shellFacts.lowPower, LowPowerFact(countdown: 5, due: false), "Settings' default is twenty seconds")
        container.settingsStore.touched()
        XCTAssertEqual(container.shellFacts.lowPower, .idle)
        for _ in 0 ..< 20 {
            ticker.fire()
        }
        XCTAssertTrue(container.shellFacts.lowPower.due)
        container.settingsStore.lowPowerHandled()
        XCTAssertEqual(container.shellFacts.lowPower, .idle)
    }

    func testACoverNeverOrTheSessionEndingRestsTheWatch() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        container.settingsStore.setDimAllowed(true)
        XCTAssertTrue(ticker.running)
        container.settingsStore.setDimAllowed(false)
        XCTAssertFalse(ticker.running, "while the dim is up there is nothing to count")
        container.settingsStore.setDimAllowed(true)
        XCTAssertTrue(ticker.running)
        container.settingsStore.setDimAfter(.never)
        let rested = await fixture.waitUntil { !self.ticker.running }
        XCTAssertTrue(rested, "Never means never")
        container.settingsStore.setDimAfter(.tenSeconds)
        let armed = await fixture.waitUntil { self.ticker.running }
        XCTAssertTrue(armed)
        fixture.network.wifi.disconnect(id: fixture.serverId)
        let ended = await fixture.waitUntil { !self.ticker.running }
        XCTAssertTrue(ended, "no session, nothing to save power for")
    }

    /// A session that stopped responding, or whose pad let go, leaves the
    /// screen alone, so the person sees what is happening.
    func testAFalteringSessionOrAnUnboundPadRestsTheWatch() async throws {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        container.settingsStore.setDimAllowed(true)
        XCTAssertTrue(ticker.running)
        container.controllersStore.unbind(slotId: "pad")
        let unbound = await fixture.waitUntil { !self.ticker.running }
        XCTAssertTrue(unbound, "no pad streams")
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        let again = await fixture.waitUntil { self.ticker.running }
        XCTAssertTrue(again)
        let conn = try XCTUnwrap(fixture.network.wifi.get(fixture.serverId))
        try XCTUnwrap(conn.client).missedAcks.store(ProtocolConstants.heartbeatMissNotResponding, ordering: .releasing)
        conn.aliveTick()
        let rested = await fixture.waitUntil { !self.ticker.running }
        XCTAssertTrue(rested, "a PC that stopped responding is something to see, not to dim")
    }

    /// A binding is remembered while its pad is away; it holds nothing then.
    func testAPadThatLeftRestsTheWatch() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        container.settingsStore.setDimAllowed(true)
        XCTAssertTrue(ticker.running)
        fixture.source.slots = []
        let rested = await fixture.waitUntil { !self.ticker.running }
        XCTAssertTrue(rested, "the binding stays, the pad is away")
        fixture.source.slots = [SatelliteModelFixture.pad]
        let armed = await fixture.waitUntil { self.ticker.running }
        XCTAssertTrue(armed, "the pad is back")
    }

    /// With Keep screen on off the phone locks on its own, so there is
    /// nothing to count down to.
    func testKeepScreenOnOffRestsTheWatch() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        container.settingsStore.setDimAllowed(true)
        XCTAssertTrue(ticker.running)
        container.settingsStore.setKeepScreenOn(false)
        let rested = await fixture.waitUntil { !self.ticker.running }
        XCTAssertTrue(rested)
        container.settingsStore.setKeepScreenOn(true)
        let armed = await fixture.waitUntil { self.ticker.running }
        XCTAssertTrue(armed)
    }
}
