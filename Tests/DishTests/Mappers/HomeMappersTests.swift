// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

final class HomeMappersTests: XCTestCase {

    func testHomeUsesTwoColumnsOnRegularIPadAndOneColumnOnCompactPhone() {
        let phone = homePageState(
            controllers: ControllersFacts(controllers: [], apply: nil, port: .usbC),
            connections: ConnectionsFacts(paired: [], found: [], scanning: false, localNetwork: .allowed, now: .distantPast),
            window: .phone
        )
        XCTAssertFalse(phone.twoColumns)
        XCTAssertEqual(phone.title, "Home")
        XCTAssertNotNil(phone.emptyControllers)
        XCTAssertNotNil(phone.emptyPCs)

        let ipad = homePageState(
            controllers: ControllersFacts(controllers: [], apply: nil, port: .usbC),
            connections: ConnectionsFacts(paired: [], found: [], scanning: false, localNetwork: .allowed, now: .distantPast),
            window: WindowFacts(width: .regular, height: .regular, shape: .landscape, widthPoints: 1194, heightPoints: 834)
        )
        XCTAssertTrue(ipad.twoColumns)
        XCTAssertEqual(ipad.pageInset, DishSpace.pageMedium)
        XCTAssertEqual(ipad.titleDisplayMode, .large)
    }

    func testContentSpaceGridLawDropsToOneColumnWhenSidebarCrushesCanvas() {
        XCTAssertEqual(twoColumnMinContentWidth, 668)
        XCTAssertEqual(gridColumnCount(availableCanvasWidth: 667, maxColumns: 2), 1)
        XCTAssertEqual(gridColumnCount(availableCanvasWidth: 668, maxColumns: 2), 2)
        XCTAssertEqual(gridColumnCount(availableCanvasWidth: 1440, maxColumns: 2), 2, "explicit 2-column cap prevents dead 3rd track")

        // iPad mini 744 pt with sidebar closed (744 - 48 = 696 >= 668 -> 2 cols) vs sidebar open (484 - 48 = 436 < 668 -> 1 col).
        XCTAssertTrue(homeUsesTwoColumns(containerWidth: 744, pageInset: DishSpace.pageMedium))
        XCTAssertFalse(homeUsesTwoColumns(containerWidth: 484, pageInset: DishSpace.pageMedium))
        XCTAssertFalse(homeResolvedTwoColumns(measuredWidth: 574, fallback: true, pageInset: DishSpace.pageMedium))
        XCTAssertTrue(homeResolvedTwoColumns(measuredWidth: 0, fallback: true, pageInset: DishSpace.pageMedium))

        let phoneLandscape = WindowFacts(width: .compact, height: .compact, shape: .landscape, widthPoints: 667, heightPoints: 375)
        let state = homePageState(
            controllers: ControllersFacts(controllers: [], apply: nil, port: .usbC),
            connections: ConnectionsFacts(paired: [], found: [], scanning: false, localNetwork: .allowed, now: .distantPast),
            window: phoneLandscape
        )
        XCTAssertFalse(state.twoColumns, "667 - 48 = 619 < 668 stays 1 column")
        XCTAssertEqual(state.titleDisplayMode, .inline)
    }

    func testHomeSurfacesOfflineAndCellularBanners() {
        let offline = homePageState(
            controllers: ControllersFacts(controllers: [], apply: nil, port: .usbC),
            connections: ConnectionsFacts(
                paired: [],
                found: [],
                scanning: false,
                localNetwork: .allowed,
                now: .distantPast,
                networkPath: .offline
            )
        )
        XCTAssertEqual(offline.networkBanner?.tone, .error)
        XCTAssertEqual(offline.networkBanner?.title, "No network connection")

        let cellular = homePageState(
            controllers: ControllersFacts(controllers: [], apply: nil, port: .usbC),
            connections: ConnectionsFacts(
                paired: [],
                found: [],
                scanning: false,
                localNetwork: .allowed,
                now: .distantPast,
                networkPath: .cellular
            )
        )
        XCTAssertEqual(cellular.networkBanner?.tone, .warning)
        XCTAssertEqual(cellular.networkBanner?.title, "On cellular")
    }

    private func sampleSatellite(
        id: String,
        name: String,
        protocolVersion: Int,
        maxControllers: Int = 16,
        otherSlots: Int = 0,
        denyReason: String? = nil,
        mouseControlGranted: Bool
    ) -> ConnectionFact {
        ConnectionFact(
            id: id,
            name: name,
            address: "192.168.1.24",
            kind: .satellite,
            state: .online(latencyMs: 3, controllers: 0),
            protocolVersion: protocolVersion,
            maxControllers: maxControllers,
            otherSlots: otherSlots,
            mouseControlGranted: mouseControlGranted,
            mouseControlDenyReason: denyReason
        )
    }

    func testPcCardHandlesProtocolV5ZeroPadMouseAndSixteenSlots() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let v5Ready = sampleSatellite(id: "lr", name: "Living Room PC", protocolVersion: 5, otherSlots: 2, mouseControlGranted: true)
        let readyCard = pcCardState(v5Ready, now: now, paired: true)
        XCTAssertEqual(readyCard.slotMeter?.summary, "2 of 16 · 0 yours · 2 elsewhere")
        XCTAssertEqual(readyCard.slotMeter?.usesPips, false)
        XCTAssertEqual(readyCard.pointerValue, "Ready")
        XCTAssertEqual(readyCard.actionsBar.first { $0.id == "mouse" }?.disabled, false)
    }

    func testPcCardDistinguishesDisabledMouseReasons() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let v4ZeroPad = sampleSatellite(id: "old", name: "Old PC", protocolVersion: 4, maxControllers: 4, mouseControlGranted: true)
        let v4Card = pcCardState(v4ZeroPad, now: now, paired: true)
        XCTAssertEqual(v4Card.pointerValue, "Needs Satellite 2.5 or later")
        XCTAssertEqual(v4Card.actionsBar.first { $0.id == "mouse" }?.disabled, true)

        let disabledByHost = sampleSatellite(
            id: "off",
            name: "Work PC",
            protocolVersion: 5,
            denyReason: ProtocolConstants.hostDenyDisabledByHost,
            mouseControlGranted: false
        )
        XCTAssertEqual(pcCardState(disabledByHost, now: now, paired: true).pointerValue, "Mouse control is off")

        let notSupported = sampleSatellite(
            id: "ns",
            name: "Linux PC",
            protocolVersion: 5,
            denyReason: ProtocolConstants.hostDenyNotSupported,
            mouseControlGranted: false
        )
        XCTAssertEqual(pcCardState(notSupported, now: now, paired: true).pointerValue, "Mouse control not supported")
    }

    func testUnsupportedControllerCardCollapsesActionBarAndUsesDeviceCopy() {
        let unsupported = ControllerFact(
            id: "u1",
            name: "Generic Stick",
            link: .bluetooth,
            batteryPercent: nil,
            destination: nil,
            supported: false
        )
        let card = controllerCardState(unsupported)
        XCTAssertFalse(card.hasActionBar)
        XCTAssertNil(card.facts)
        XCTAssertNil(card.page)
        XCTAssertEqual(card.statusText, "Can’t be read on iPhone")
    }
}
