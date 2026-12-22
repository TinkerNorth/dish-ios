// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import XCTest
@testable import Dish

private enum URLRouterFixture {
    static let pad = ControllerFact(
        id: "ds",
        name: "DualSense",
        link: .usbC,
        batteryPercent: 80,
        destination: DestinationFact(id: "lr", name: "Living Room PC", health: .online),
        family: .dualSense,
        emulateAs: .dualSense,
        features: []
    )

    static let lentTouchpadPad = ControllerFact(
        id: "xbox-1",
        name: "Xbox Wireless",
        link: .bluetooth,
        batteryPercent: 75,
        destination: DestinationFact(id: "lr", name: "Living Room PC", health: .online),
        family: .xbox,
        emulateAs: .dualSense,
        features: [],
        surfaces: [.touchpad]
    )

    static let unboundPad = ControllerFact(
        id: "unbound",
        name: "Xbox Wireless",
        link: .bluetooth,
        batteryPercent: 75,
        destination: nil,
        family: .xbox,
        emulateAs: .xboxWireless,
        features: []
    )

    static let satelliteV5Ready = ConnectionFact(
        id: "lr",
        name: "Living Room PC",
        address: "192.168.1.40",
        kind: .satellite,
        state: .online(latencyMs: 3, controllers: 0),
        protocolVersion: 5,
        mouseControlGranted: true
    )

    static let satelliteV4Bound = ConnectionFact(
        id: "den",
        name: "Den PC",
        address: "192.168.1.41",
        kind: .satellite,
        state: .online(latencyMs: 4, controllers: 1),
        boundControllerIds: ["ds"],
        protocolVersion: 4,
        mouseControlGranted: true
    )

    static let offlinePC = ConnectionFact(
        id: "office",
        name: "Office PC",
        address: "192.168.1.42",
        kind: .satellite,
        state: .offline(lastSeen: nil),
        protocolVersion: 5,
        mouseControlGranted: true
    )
}

/// Exhaustive coverage of `dish://` deep link parsing (`N-12`, `D-86.1`),
/// including canonical aliases, `?protocol=` prefill, and zero-auto-mutation rejection.
final class DishURLRouterParsingTests: XCTestCase {

    private func parse(_ string: String) throws -> DishURLRoute? {
        let url = try XCTUnwrap(URL(string: string), "valid test URL: \(string)")
        return parseDishURL(url)
    }

    func testParsesAllSupportedRoutesAndCanonicalAliases() throws {
        XCTAssertEqual(try parse("dish://home"), .home)
        XCTAssertEqual(try parse("DISH://Home/"), .home)
        XCTAssertEqual(try parse("dish://binding/pad-1"), .binding(id: "pad-1"))
        XCTAssertEqual(try parse("dish://bindings/pad-1"), .binding(id: "pad-1"))
        XCTAssertEqual(try parse("dish://bindings"), .home)
        XCTAssertEqual(try parse("dish://controllers"), .controllers)
        XCTAssertEqual(try parse("dish://controllers/"), .controllers)
        XCTAssertEqual(try parse("dish://controllers/pad-1"), .controller(id: "pad-1"))
        XCTAssertEqual(try parse("dish://controller/pad-1"), .controller(id: "pad-1"))
        XCTAssertEqual(try parse("dish://connections"), .connections)
        XCTAssertEqual(try parse("dish://connections/"), .connections)
        XCTAssertEqual(try parse("dish://connections/mid%3Aoffice"), .pc(id: "mid:office"))
        XCTAssertEqual(try parse("dish://pc/mid%3Aoffice"), .pc(id: "mid:office"))
        XCTAssertEqual(try parse("dish://pc/wifi:192.168.1.50:9876"), .pc(id: "wifi:192.168.1.50:9876"))
        XCTAssertEqual(try parse("dish://settings"), .settings)
        XCTAssertEqual(try parse("dish://diagnostics"), .diagnostics)
        XCTAssertEqual(try parse("dish://setup"), .setup)
        XCTAssertEqual(try parse("dish://scan"), .scan)
        XCTAssertEqual(try parse("dish://custom-connection"), .customConnection(nil))
        XCTAssertEqual(try parse("dish://play/gamepad"), .play(.gamepad, targetId: nil))
        XCTAssertEqual(try parse("dish://play/touchpad"), .play(.touchpad, targetId: nil))
        XCTAssertEqual(try parse("dish://play/touchpad?id=xbox-1"), .play(.touchpad, targetId: "xbox-1"))
        XCTAssertEqual(try parse("dish://play/mouse"), .play(.mouse, targetId: nil))
        XCTAssertEqual(try parse("dish://PLAY/Mouse?id=lr"), .play(.mouse, targetId: "lr"))
        XCTAssertEqual(try parse("dish://dim"), .dim)
    }

    func testCustomConnectionPrefillsProtocolAndTransportWithoutAutoConnecting() throws {
        let sat = try parse("dish://custom-connection?host=192.168.1.50&port=9443&udp=9876")
        XCTAssertEqual(
            sat,
            .customConnection(CustomConnectionPrefill(transport: .satellite, address: "192.168.1.50:9443", udpPort: "9876"))
        )

        let protocolOnlyMoonlight = try parse("dish://custom-connection?protocol=moonlight")
        XCTAssertEqual(
            protocolOnlyMoonlight,
            .customConnection(CustomConnectionPrefill(transport: .moonlight, address: "", udpPort: ""))
        )

        let protocolOnlySatellite = try parse("dish://custom-connection?protocol=satellite")
        XCTAssertEqual(
            protocolOnlySatellite,
            .customConnection(CustomConnectionPrefill(transport: .satellite, address: "", udpPort: ""))
        )

        let protocolMoonlight = try parse("dish://custom-connection?protocol=moonlight&host=gaming.local&port=47989&udp=9876")
        XCTAssertEqual(
            protocolMoonlight,
            .customConnection(CustomConnectionPrefill(transport: .moonlight, address: "gaming.local:47989", udpPort: ""))
        )

        let ipv6 = try parse("dish://custom-connection?host=fd00::1&port=9443")
        XCTAssertEqual(
            ipv6,
            .customConnection(CustomConnectionPrefill(transport: .satellite, address: "[fd00::1]:9443", udpPort: ""))
        )

        let transportMoonlight = try parse("dish://custom-connection?transport=moonlight&address=gaming.local:47989")
        XCTAssertEqual(
            transportMoonlight,
            .customConnection(CustomConnectionPrefill(transport: .moonlight, address: "gaming.local:47989", udpPort: ""))
        )

        let invalidPort = try parse("dish://custom-connection?host=192.168.1.50&port=99999&udp=0")
        XCTAssertEqual(
            invalidPort,
            .customConnection(CustomConnectionPrefill(transport: .satellite, address: "192.168.1.50", udpPort: ""))
        )
    }

    func testRejectsUnknownSchemesMutatingRoutesInvalidProtocolsAndMalformedPaths() throws {
        let rejected = [
            "https://dish.tinkernorth.com/home",
            "http://home",
            "dish://",
            "dish://unknown",
            "dish://home/extra",
            "dish://controller",
            "dish://controller/",
            "dish://binding",
            "dish://binding/",
            "dish://binding/pad-1/unbind",
            "dish://bindings/pad-1/unbind",
            "dish://controller/pad-1/unbind",
            "dish://controllers/pad-1/unbind",
            "dish://pc",
            "dish://pc/lr/forget",
            "dish://connections/lr/forget",
            "dish://pc/lr/connect",
            "dish://unbind/pad-1",
            "dish://forget/lr",
            "dish://pair/lr",
            "dish://connect/lr",
            "dish://play",
            "dish://play/keyboard",
            "dish://play/gamepad/extra",
            "dish://play/mouse?id=bad%0Aid",
            "dish://settings/reset",
            "dish://custom-connection?protocol=bluetooth",
            "dish://custom-connection?protocol=bluetooth&host=192.168.1.50",
            "dish://custom-connection?protocol=bad&transport=moonlight",
            "dish://custom-connection?transport=bluetooth&host=192.168.1.50",
            "dish://custom-connection?host=bad%0Ahost",
            "dish://controller/bad%0Aid",
            "dish://controller/" + String(repeating: "a", count: 300)
        ]
        for candidate in rejected {
            XCTAssertNil(try parse(candidate), "must reject \(candidate)")
        }
    }
}

/// Resolution tests for `dishURLPlan`: primer-safe scan, unknown-ID calm fallback
/// (`D-86` Rule 5), and Mouse / Touchpad eligibility & aiming.
final class DishURLRouterPlanTests: XCTestCase {

    func testScanRouteNeverBypassesLocalNetworkPrimer() {
        let unprimed = dishURLPlan(.scan, canScan: false)
        XCTAssertEqual(unprimed.events, [.wake, .closePlay, .closeSheet, .select(.connections)])
        XCTAssertFalse(unprimed.startScan, "unprimed or denied dish://scan navigates to Connections without firing a scan")

        let primed = dishURLPlan(.scan, canScan: true)
        XCTAssertEqual(primed.events, [.wake, .closePlay, .closeSheet, .select(.connections)])
        XCTAssertTrue(primed.startScan)
    }

    func testUnknownControllerAndPcIdsFallBackCalmlyWithLocalizedNotice() {
        let missingBinding = dishURLPlan(.binding(id: "ghost"), canScan: false, controllers: [URLRouterFixture.pad])
        XCTAssertEqual(missingBinding.events, [.wake, .closePlay, .closeSheet, .select(.home)])
        XCTAssertEqual(missingBinding.toastMessage, "Binding not found.")

        let foundBinding = dishURLPlan(.binding(id: "ds"), canScan: false, controllers: [URLRouterFixture.pad])
        XCTAssertEqual(
            foundBinding.events,
            [.wake, .closePlay, .closeSheet, .select(.home), .show(.editBinding(controllerId: "ds", preselectedPcId: nil), in: .home)]
        )
        XCTAssertNil(foundBinding.toastMessage)

        let missingPad = dishURLPlan(.controller(id: "ghost"), canScan: false, controllers: [URLRouterFixture.pad])
        XCTAssertEqual(missingPad.events, [.wake, .closePlay, .closeSheet, .select(.controllers)])
        XCTAssertEqual(missingPad.toastMessage, "Controller not found.")

        let foundPad = dishURLPlan(.controller(id: "ds"), canScan: false, controllers: [URLRouterFixture.pad])
        XCTAssertEqual(
            foundPad.events,
            [.wake, .closePlay, .closeSheet, .select(.controllers), .show(.controller(id: "ds"), in: .controllers)]
        )
        XCTAssertNil(foundPad.toastMessage)

        let missingPC = dishURLPlan(.pc(id: "ghost"), canScan: false, paired: [URLRouterFixture.satelliteV5Ready])
        XCTAssertEqual(missingPC.events, [.wake, .closePlay, .closeSheet, .select(.connections)])
        XCTAssertEqual(missingPC.toastMessage, "PC not found.")

        let foundPC = dishURLPlan(.pc(id: "lr"), canScan: false, paired: [URLRouterFixture.satelliteV5Ready])
        XCTAssertEqual(
            foundPC.events,
            [.wake, .closePlay, .closeSheet, .select(.connections), .show(.pcDetail(id: "lr"), in: .connections)]
        )
        XCTAssertNil(foundPC.toastMessage)
    }

    func testMouseRouteAimsEligibleSatelliteOrFallsBackCalmly() {
        let autoV5 = dishURLPlan(
            .play(.mouse, targetId: nil),
            canScan: false,
            paired: [URLRouterFixture.offlinePC, URLRouterFixture.satelliteV4Bound, URLRouterFixture.satelliteV5Ready]
        )
        XCTAssertEqual(autoV5.events, [.wake, .openPlay(.mouse)])
        XCTAssertEqual(autoV5.aim, .mouse(connectionId: "lr"), "auto-selection prefers online Satellite v5")
        XCTAssertNil(autoV5.toastMessage)

        let explicitV4 = dishURLPlan(
            .play(.mouse, targetId: "den"),
            canScan: false,
            paired: [URLRouterFixture.satelliteV4Bound, URLRouterFixture.satelliteV5Ready]
        )
        XCTAssertEqual(explicitV4.events, [.wake, .openPlay(.mouse)])
        XCTAssertEqual(explicitV4.aim, .mouse(connectionId: "den"))

        let explicitOffline = dishURLPlan(
            .play(.mouse, targetId: "office"),
            canScan: false,
            paired: [URLRouterFixture.offlinePC, URLRouterFixture.satelliteV5Ready]
        )
        XCTAssertEqual(explicitOffline.events, [.wake, .closePlay, .closeSheet, .select(.connections)])
        XCTAssertNil(explicitOffline.aim)
        XCTAssertEqual(explicitOffline.toastMessage, "No online PC has mouse control ready.")

        let noneEligible = dishURLPlan(.play(.mouse, targetId: nil), canScan: false, paired: [URLRouterFixture.offlinePC])
        XCTAssertEqual(noneEligible.events, [.wake, .closePlay, .closeSheet, .select(.connections)])
        XCTAssertNil(noneEligible.aim)
        XCTAssertEqual(noneEligible.toastMessage, "No online PC has mouse control ready.")
    }

    func testTouchpadRouteAimsEligibleBoundPadOrFallsBackCalmly() {
        let lentPreferred = dishURLPlan(
            .play(.touchpad, targetId: nil),
            canScan: false,
            controllers: [URLRouterFixture.pad, URLRouterFixture.lentTouchpadPad]
        )
        XCTAssertEqual(lentPreferred.events, [.wake, .openPlay(.touchpad)])
        XCTAssertEqual(lentPreferred.aim, .slot(slotId: "xbox-1"), "prefers physical pad lending .touchpad surface")
        XCTAssertNil(lentPreferred.toastMessage)

        let explicitOnline = dishURLPlan(
            .play(.touchpad, targetId: "ds"),
            canScan: false,
            controllers: [URLRouterFixture.pad, URLRouterFixture.lentTouchpadPad]
        )
        XCTAssertEqual(explicitOnline.events, [.wake, .openPlay(.touchpad)])
        XCTAssertEqual(explicitOnline.aim, .slot(slotId: "ds"))

        let unboundFallback = dishURLPlan(
            .play(.touchpad, targetId: nil),
            canScan: false,
            controllers: [URLRouterFixture.unboundPad]
        )
        XCTAssertEqual(unboundFallback.events, [.wake, .closePlay, .closeSheet, .select(.controllers)])
        XCTAssertNil(unboundFallback.aim)
        XCTAssertEqual(unboundFallback.toastMessage, "No bound controller is ready for the touchpad.")
    }

    func testPlansCoreRoutesAndAvoidsRedundantSelectionWhenAlreadyOnTargetDetail() {
        XCTAssertEqual(dishURLPlan(.home, canScan: false).events, [.wake, .closePlay, .closeSheet, .select(.home)])
        XCTAssertEqual(dishURLPlan(.controllers, canScan: false).events, [.wake, .closePlay, .closeSheet, .select(.controllers)])
        XCTAssertEqual(dishURLPlan(.connections, canScan: false).events, [.wake, .closePlay, .closeSheet, .select(.connections)])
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
        XCTAssertEqual(dishURLPlan(.dim, canScan: false).events, [.dim])

        let alreadyThere = NavigationState(tab: .controllers, paths: [.controllers: [.controller(id: "ds")]])
        let events = dishURLPlan(.controller(id: "ds"), canScan: false, controllers: [URLRouterFixture.pad]).events
        XCTAssertEqual(adjustedDeepLinkEvents(events, state: alreadyThere), [.wake, .closePlay, .closeSheet])

        let alreadyEditing = NavigationState(
            tab: .home,
            paths: [.home: [.editBinding(controllerId: "ds", preselectedPcId: "lr")]]
        )
        let bindingEvents = dishURLPlan(.binding(id: "ds"), canScan: false, controllers: [URLRouterFixture.pad]).events
        XCTAssertEqual(adjustedDeepLinkEvents(bindingEvents, state: alreadyEditing), [.wake, .closePlay, .closeSheet])
    }
}
