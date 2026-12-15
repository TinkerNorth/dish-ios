// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest
@testable import Dish

/// Exhaustive coverage of `dish://` deep link parsing and routing (`N-12`),
/// including the strict zero-auto-mutation security law and primer safety.
final class DishURLRouterTests: XCTestCase {

    private func parse(_ string: String) throws -> DishURLRoute? {
        let url = try XCTUnwrap(URL(string: string), "valid test URL: \(string)")
        return parseDishURL(url)
    }

    func testParsesAllSupportedNavigationAndUtilityRoutes() throws {
        XCTAssertEqual(try parse("dish://home"), .home)
        XCTAssertEqual(try parse("DISH://Home/"), .home)
        XCTAssertEqual(try parse("dish://controllers"), .controllers)
        XCTAssertEqual(try parse("dish://controller/pad-1"), .controller(id: "pad-1"))
        XCTAssertEqual(try parse("dish://connections"), .connections)
        XCTAssertEqual(try parse("dish://pc/mid%3Aoffice"), .pc(id: "mid:office"))
        XCTAssertEqual(try parse("dish://pc/wifi:192.168.1.50:9876"), .pc(id: "wifi:192.168.1.50:9876"))
        XCTAssertEqual(try parse("dish://settings"), .settings)
        XCTAssertEqual(try parse("dish://diagnostics"), .diagnostics)
        XCTAssertEqual(try parse("dish://setup"), .setup)
        XCTAssertEqual(try parse("dish://scan"), .scan)
        XCTAssertEqual(try parse("dish://custom-connection"), .customConnection(nil))
        XCTAssertEqual(try parse("dish://play/gamepad"), .play(.gamepad))
        XCTAssertEqual(try parse("dish://play/touchpad"), .play(.touchpad))
        XCTAssertEqual(try parse("dish://play/mouse"), .play(.mouse))
        XCTAssertEqual(try parse("dish://PLAY/Mouse"), .play(.mouse))
        XCTAssertEqual(try parse("dish://dim"), .dim)
    }

    func testCustomConnectionPrefillsSatelliteAndMoonlightWithoutAutoConnecting() throws {
        let sat = try parse("dish://custom-connection?host=192.168.1.50&port=9443&udp=9876")
        XCTAssertEqual(
            sat,
            .customConnection(CustomConnectionPrefill(transport: .satellite, address: "192.168.1.50:9443", udpPort: "9876"))
        )

        let ipv6 = try parse("dish://custom-connection?host=fd00::1&port=9443")
        XCTAssertEqual(
            ipv6,
            .customConnection(CustomConnectionPrefill(transport: .satellite, address: "[fd00::1]:9443", udpPort: ""))
        )

        let moonlight = try parse("dish://custom-connection?transport=moonlight&address=gaming.local:47989&udp=9876")
        XCTAssertEqual(
            moonlight,
            .customConnection(CustomConnectionPrefill(transport: .moonlight, address: "gaming.local:47989", udpPort: ""))
        )

        let invalidPort = try parse("dish://custom-connection?host=192.168.1.50&port=99999&udp=0")
        XCTAssertEqual(
            invalidPort,
            .customConnection(CustomConnectionPrefill(transport: .satellite, address: "192.168.1.50", udpPort: ""))
        )

        let plan = try dishURLPlan(XCTUnwrap(sat), canScan: true)
        XCTAssertFalse(plan.startScan)
        XCTAssertEqual(
            plan.events,
            [
                .wake,
                .closePlay,
                .select(.connections),
                .openSheet(.addByAddressPrefilled(CustomConnectionPrefill(
                    transport: .satellite,
                    address: "192.168.1.50:9443",
                    udpPort: "9876"
                )))
            ]
        )
    }

    func testRejectsUnknownSchemesMutatingRoutesAndMalformedPaths() throws {
        let rejected = [
            "https://dish.tinkernorth.com/home",
            "http://home",
            "dish://",
            "dish://unknown",
            "dish://home/extra",
            "dish://controller",
            "dish://controller/",
            "dish://controller/pad-1/unbind",
            "dish://pc",
            "dish://pc/lr/forget",
            "dish://pc/lr/connect",
            "dish://unbind/pad-1",
            "dish://forget/lr",
            "dish://pair/lr",
            "dish://connect/lr",
            "dish://play",
            "dish://play/keyboard",
            "dish://play/gamepad/extra",
            "dish://settings/reset",
            "dish://custom-connection?transport=bluetooth&host=192.168.1.50",
            "dish://controller/bad%0Aid",
            "dish://controller/" + String(repeating: "a", count: 300)
        ]
        for candidate in rejected {
            XCTAssertNil(try parse(candidate), "must reject \(candidate)")
        }
    }

    func testScanRouteNeverBypassesLocalNetworkPrimer() {
        let unprimed = dishURLPlan(.scan, canScan: false)
        XCTAssertEqual(unprimed.events, [.wake, .closePlay, .closeSheet, .select(.connections)])
        XCTAssertFalse(unprimed.startScan, "unprimed or denied dish://scan navigates to Connections without firing a scan")

        let primed = dishURLPlan(.scan, canScan: true)
        XCTAssertEqual(primed.events, [.wake, .closePlay, .closeSheet, .select(.connections)])
        XCTAssertTrue(primed.startScan)
    }

    func testPlansEveryRouteWithoutAutoMutation() {
        XCTAssertEqual(dishURLPlan(.home, canScan: false).events, [.wake, .closePlay, .closeSheet, .select(.home)])
        XCTAssertEqual(dishURLPlan(.controllers, canScan: false).events, [.wake, .closePlay, .closeSheet, .select(.controllers)])
        XCTAssertEqual(
            dishURLPlan(.controller(id: "ds"), canScan: false).events,
            [.wake, .closePlay, .closeSheet, .select(.controllers), .show(.controller(id: "ds"), in: .controllers)]
        )
        XCTAssertEqual(dishURLPlan(.connections, canScan: false).events, [.wake, .closePlay, .closeSheet, .select(.connections)])
        XCTAssertEqual(
            dishURLPlan(.pc(id: "lr"), canScan: false).events,
            [.wake, .closePlay, .closeSheet, .select(.connections), .show(.pcDetail(id: "lr"), in: .connections)]
        )
        XCTAssertEqual(dishURLPlan(.settings, canScan: false).events, [.wake, .closePlay, .closeSheet, .select(.settings)])
        XCTAssertEqual(
            dishURLPlan(.diagnostics, canScan: false).events,
            [.wake, .closePlay, .closeSheet, .select(.settings), .show(.diagnostics, in: .settings)]
        )
        XCTAssertEqual(dishURLPlan(.setup, canScan: false).events, [.wake, .openSetup(.guide)])
        XCTAssertEqual(
            dishURLPlan(.customConnection(nil), canScan: false).events,
            [.wake, .closePlay, .select(.connections), .openSheet(.addByAddress)]
        )
        XCTAssertEqual(dishURLPlan(.play(.gamepad), canScan: false).events, [.wake, .openPlay(.gamepad)])
        XCTAssertEqual(dishURLPlan(.play(.touchpad), canScan: false).events, [.wake, .openPlay(.touchpad)])
        XCTAssertEqual(dishURLPlan(.play(.mouse), canScan: false).events, [.wake, .openPlay(.mouse)])
        XCTAssertEqual(dishURLPlan(.dim, canScan: false).events, [.dim])
    }
}
