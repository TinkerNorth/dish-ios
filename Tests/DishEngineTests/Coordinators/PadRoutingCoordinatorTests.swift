// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Where the bound pads' input goes and what follows each publication, over
/// a pad source and a pool with no socket behind it.
@MainActor
final class PadRoutingCoordinatorTests: XCTestCase {

    private func makeRoutes() throws -> (routes: PadRoutingCoordinator, network: NetworkStack) {
        let defaults = try TestDefaults.fresh(self)
        let pads = ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad]), defaults: defaults)
        let network = TestNetwork.stack(defaults: defaults)
        return (PadRoutingCoordinator(pads: pads, network: network), network)
    }

    func testEveryPublicationIsFollowedByThePicksTheBatteryAndDiscovery() throws {
        let (routes, _) = try makeRoutes()
        var followed: [String] = []
        routes.wire { hooks in
            hooks.onPushTrackpadPicks = { followed.append("picks") }
            hooks.onSyncOnScreenBattery = { followed.append("battery") }
            hooks.onSyncDiscovery = { followed.append("discovery") }
        }

        routes.refresh()

        XCTAssertEqual(followed, ["picks", "battery", "discovery"])
    }

    func testTheOnScreenPadHasNoMotionUntilThePlaySurfaceSaysWhatThisDeviceCarries() throws {
        let (routes, _) = try makeRoutes()
        XCTAssertEqual(
            routes.onScreenCapabilities,
            ControllerCapabilities(hasMotion: false, hasTouchpad: true, hasRumble: true, hasBattery: true)
        )

        let carried = ControllerCapabilities(hasMotion: true, hasTouchpad: true, hasRumble: true, hasBattery: true)
        routes.wire { $0.readOnScreenCapabilities = { carried } }

        XCTAssertEqual(routes.onScreenCapabilities, carried)
    }

    func testASatelliteIsToldTheFlagsOfEachPadItCarries() throws {
        let (routes, network) = try makeRoutes()
        let den = network.poolSatellite("den")
        let pad = SatelliteModelFixture.pad
        XCTAssertTrue(network.hub.bind(slotId: pad.id, connectionId: den.id, capabilities: pad.capabilities, emulateAs: .dualSense))
        var withoutRumble = ForwardingFlags()
        withoutRumble.rumble = false
        routes.wire { hooks in
            hooks.readForwardingFlags = { $0 == pad.id ? withoutRumble : ForwardingFlags() }
        }

        routes.pushSlotFlags()

        XCTAssertEqual(den.slotTable.slotFlags, [pad.id: withoutRumble])
    }

    func testAPadBoundToAPCWithoutASessionHasNoRouteYet() throws {
        let (routes, network) = try makeRoutes()
        let den = network.poolSatellite("den")
        let pad = SatelliteModelFixture.pad
        XCTAssertTrue(network.hub.bind(slotId: pad.id, connectionId: den.id, capabilities: pad.capabilities, emulateAs: .dualSense))

        routes.refresh()

        XCTAssertNil(routes.routing.table.get(pad.id), "input has nowhere to go until the session is up")
    }

    func testMoonlightFeedbackWiringAndForgettingDesireRunCleanly() throws {
        let (routes, _) = try makeRoutes()
        routes.wireMoonlightFeedback()
        routes.forgetMoonlightDesire()
        routes.refresh()
        XCTAssertNil(routes.routing.table.get(SatelliteModelFixture.pad.id))
    }
}
