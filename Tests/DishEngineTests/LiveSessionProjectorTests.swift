// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Counts how often the projector asks whether a play screen is up.
@MainActor
private final class PlayScreenProbe {
    private(set) var reads = 0

    func read() -> Bool {
        reads += 1
        return true
    }
}

/// Only the count of bound controllers that are present depends on the play
/// screen: the facts the tab root reads (a live session, the badge count, a
/// troubled session) are built without asking for it.
@MainActor
final class LiveSessionProjectorTests: XCTestCase {

    func testOnlyTheBoundControllerCountAsksForThePlayScreen() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        defer { container.shutdown() }
        let live = container.poolSatellite("projector")
        XCTAssertTrue(container.network.hub.bind(
            slotId: onScreenSlotId,
            connectionId: live.id,
            capabilities: .none,
            emulateAs: .xboxWireless
        ))
        live.setSessionState(.live)
        let probe = PlayScreenProbe()
        let projector = LiveSessionProjector(
            network: container.network,
            pads: container.pads,
            connections: container.coordinators.connections,
            lowPower: container.coordinators.lowPower,
            dimDrift: container.coordinators.dimDrift,
            isPlayScreenActive: probe.read
        )

        XCTAssertTrue(projector.hasLiveSession)
        XCTAssertEqual(projector.connectionsBadgeCount, 0)
        XCTAssertFalse(projector.hasTroubledSession)
        XCTAssertEqual(probe.reads, 0, "the tab root's facts must not read the play screen")

        XCTAssertTrue(projector.hasLiveBoundController, "the on-screen controller counts while its play screen is up")
        XCTAssertEqual(projector.liveSessionsWithoutLatency.map(\.active), [1])
        XCTAssertGreaterThan(probe.reads, 0)
    }
}
