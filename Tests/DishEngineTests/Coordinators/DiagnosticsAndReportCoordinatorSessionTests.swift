// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Diagnostics over a live satellite: the session's card carries its
/// counters and its round trips, the bound pad its side of the wire, and
/// the recorder its link coming up and the pad binding.
@MainActor
final class DiagnosticsAndReportCoordinatorSessionTests: XCTestCase {

    private var fixture: SatelliteModelFixture!

    override func setUp() async throws {
        try await super.setUp()
        fixture = try SatelliteModelFixture(self)
    }

    override func tearDown() async throws {
        fixture?.container.diagnosticsStore.pageDisappeared(.diagnostics)
        fixture?.tearDown()
        fixture = nil
        try await super.tearDown()
    }

    func testALiveSessionTellsItsCountersAndItsBoundPad() async throws {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        fixture.container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        let applied = await fixture.waitUntil { self.fixture.container.bindingProgress == .done }
        XCTAssertTrue(applied)
        let measured = await fixture.waitUntil(timeout: 8) { self.fixture.container.shellFacts.session?.latencyMs != nil }
        XCTAssertTrue(measured, "the window seeds from the heartbeat acks")
        fixture.container.diagnosticsStore.pageAppeared(.diagnostics)
        let host = try XCTUnwrap(fixture.container.shellFacts.diagnostics.hosts.first)
        XCTAssertEqual(host.summary.name, "Den PC")
        XCTAssertTrue(host.facts.live)
        XCTAssertEqual(host.facts.settledProtocol, ProtocolConstants.protocolVersion)
        XCTAssertGreaterThan(host.counters.sent, 0, "the heartbeat left at once")
        XCTAssertGreaterThan(host.counters.received, 0, "its ack came back")
        XCTAssertEqual(host.counters.replayGuard, host.counters.received, "every datagram so far was fresh")
        XCTAssertGreaterThan(host.facts.latency.samples, 0)
        let pad = try XCTUnwrap(fixture.container.shellFacts.diagnostics.pads.first)
        XCTAssertEqual(pad.controller.destination?.name, "Den PC")
        XCTAssertEqual(pad.wire?.controllerIndex, 0)
        XCTAssertEqual(pad.wire?.confirmed, true)
        let kinds = fixture.container.shellFacts.diagnosticsEvents.map(\.kind)
        XCTAssertTrue(kinds.contains(.linkChanged), "the link came up: \(kinds)")
        XCTAssertTrue(kinds.contains(.padBound), "the pad bound: \(kinds)")
    }
}
