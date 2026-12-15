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

    func testUnboundControllerWithPairedPCOpensUnifiedControllerPageForBinding() {
        let pc = ConnectionFact(
            id: "lr",
            name: "Living Room PC",
            address: "192.168.1.10",
            kind: .satellite,
            state: .online(latencyMs: 3, controllers: 0)
        )
        let pad = ControllerFact(id: "ds", name: "DualSense", link: .bluetooth, batteryPercent: 75, destination: nil)
        let card = controllerCardState(pad, paired: [pc])
        XCTAssertEqual(card.page, .controller(id: "ds"))
        XCTAssertEqual(card.primaryAction?.title, "Bind")
        XCTAssertEqual(card.primaryAction?.action, .open(.controller(id: "ds")))
        XCTAssertNil(card.configure, "no duplicate second configure button when Bind opens ControllerPage")

        let noPcCard = controllerCardState(pad, paired: [])
        XCTAssertEqual(noPcCard.primaryAction?.title, "Add a connection")
        XCTAssertEqual(noPcCard.primaryAction?.action, .perform(.findPC))
        XCTAssertEqual(noPcCard.configure?.page, .controller(id: "ds"))
    }

    func testHomeSurfacesLiveDiscoveredSatellitesAndMoonlightHostsBelowPairedAndCalmWhenSettled() {
        let pairedSat = sampleSatellite(id: "sat-paired", name: "Office PC", protocolVersion: 5, mouseControlGranted: true)
        let foundSat = ConnectionFact(id: "sat-found", name: "Den PC", address: "192.168.1.40", kind: .satellite, state: .needsPairing)
        let foundMoonlight = ConnectionFact(
            id: "moonlight:192.168.1.50",
            name: "Stream Rig",
            address: "192.168.1.50",
            kind: .moonlight,
            state: .needsPairing
        )
        let state = homePageState(
            controllers: ControllersFacts(controllers: [], apply: nil, port: .usbC),
            connections: ConnectionsFacts(
                paired: [pairedSat],
                found: [foundSat, foundMoonlight],
                scanning: true,
                localNetwork: .allowed,
                localNetworkPrimed: true,
                now: .distantPast
            )
        )
        XCTAssertFalse(state.scanning, "settled non-empty Home keeps scanning loader quiet")
        XCTAssertNil(state.emptyPCs)
        XCTAssertEqual(state.pcsTitle, "PCs")
        XCTAssertEqual(state.manageConnectionsTitle, "Manage connections")
        XCTAssertEqual(
            state.connectionsMenu,
            HomeConnectionsMenuState(manageTitle: "Manage connections", customTitle: "Custom connection")
        )
        XCTAssertNil(state.addControllerTitle, "toolbar Add a controller hides when EmptyControllerCard already offers it")
        XCTAssertEqual(state.pcCards.map(\.id), ["sat-paired", "sat-found", "moonlight:192.168.1.50"])
        XCTAssertEqual(state.pcCards[1].statusText, "Found")
        XCTAssertEqual(state.pcCards[1].actionsBar.first?.action, .pair(serverId: "sat-found"))
        XCTAssertEqual(state.pcCards[2].detail, "Moonlight host · 192.168.1.50")
        XCTAssertEqual(state.pcCards[2].statusText, "Found")
        XCTAssertEqual(state.pcCards[2].actionsBar.first?.action, .pair(serverId: "moonlight:192.168.1.50"))
    }

    func testHomeEmptyStatesDifferentiateScanningAndPrimer() {
        let scanningEmpty = homePageState(
            controllers: ControllersFacts(controllers: [], apply: nil, port: .usbC),
            connections: ConnectionsFacts(
                paired: [],
                found: [],
                scanning: true,
                localNetwork: .allowed,
                localNetworkPrimed: true,
                now: .distantPast
            )
        )
        XCTAssertTrue(scanningEmpty.scanning)
        XCTAssertFalse(scanningEmpty.needsLocalNetworkPrimer)
        XCTAssertFalse(scanningEmpty.localNetworkDenied)
        XCTAssertTrue(scanningEmpty.canRefresh, "primed Home allows pull-to-refresh")
        XCTAssertEqual(scanningEmpty.emptyPCs?.scanningText, "Looking for PCs on your network…")
        XCTAssertEqual(scanningEmpty.emptyPCs?.primaryAction, .addConnection)
        XCTAssertEqual(scanningEmpty.emptyPCs?.primaryTitle, "Add a connection")
        XCTAssertEqual(scanningEmpty.emptyPCs?.customTitle, "Custom connection")

        let unprimed = homePageState(
            controllers: ControllersFacts(controllers: [], apply: nil, port: .usbC),
            connections: ConnectionsFacts(
                paired: [],
                found: [],
                scanning: true,
                localNetwork: .unknown,
                localNetworkPrimed: false,
                now: .distantPast
            )
        )
        XCTAssertFalse(unprimed.scanning, "unprimed Home must not fake an active scanning loader")
        XCTAssertTrue(unprimed.needsLocalNetworkPrimer)
        XCTAssertFalse(unprimed.canRefresh, "unprimed Home gates pull-to-refresh behind the D-67/D-83.1 primer")
        XCTAssertNil(unprimed.emptyPCs?.scanningText)
        XCTAssertEqual(unprimed.emptyPCs?.primaryAction, .continuePrimer)
        XCTAssertEqual(unprimed.emptyPCs?.primaryTitle, "Continue")
        XCTAssertEqual(unprimed.emptyPCs?.customTitle, "Custom connection")
    }

    func testHomeEmptyStateSurfacesLocalNetworkDeniedWithCustomConnection() {
        let settingsURL = URL(string: "app-settings:")
        let denied = homePageState(
            controllers: ControllersFacts(controllers: [], apply: nil, port: .usbC),
            connections: ConnectionsFacts(
                paired: [],
                found: [],
                scanning: false,
                localNetwork: .denied,
                localNetworkPrimed: true,
                now: .distantPast
            ),
            settingsURL: settingsURL
        )
        XCTAssertFalse(denied.scanning)
        XCTAssertFalse(denied.needsLocalNetworkPrimer)
        XCTAssertTrue(denied.localNetworkDenied)
        XCTAssertFalse(denied.canRefresh, "denied Local Network disables pull-to-refresh on Home")
        XCTAssertNil(denied.denied, "empty Home surfaces denial inline inside emptyPCs without duplicate blocker")
        XCTAssertEqual(denied.emptyPCs?.primaryAction, .openSettings)
        XCTAssertEqual(denied.emptyPCs?.primaryTitle, "Open Settings")
        XCTAssertEqual(denied.emptyPCs?.customTitle, "Custom connection")
    }

    func testEmptyHomeHidesManageConnectionsAndToolbarMenuAndPopulatedControllersRestoreToolbarButton() {
        let fullyEmpty = homePageState(
            controllers: ControllersFacts(controllers: [], apply: nil, port: .usbC),
            connections: ConnectionsFacts(
                paired: [],
                found: [],
                scanning: false,
                localNetwork: .allowed,
                localNetworkPrimed: true,
                now: .distantPast
            )
        )
        XCTAssertEqual(fullyEmpty.pcsTitle, "PCs")
        XCTAssertNil(fullyEmpty.manageConnectionsTitle, "0-PC Home hides Manage connections link")
        XCTAssertNil(fullyEmpty.connectionsMenu, "0-PC Home omits duplicate + menu")
        XCTAssertNil(fullyEmpty.addControllerTitle, "0-controller Home omits duplicate toolbar button")

        let pad = ControllerFact(id: "ds", name: "DualSense", link: .usbC, batteryPercent: 80, destination: nil)
        let withControllerOnly = homePageState(
            controllers: ControllersFacts(controllers: [pad], apply: nil, port: .usbC),
            connections: ConnectionsFacts(
                paired: [],
                found: [],
                scanning: false,
                localNetwork: .allowed,
                localNetworkPrimed: true,
                now: .distantPast
            )
        )
        XCTAssertEqual(withControllerOnly.addControllerTitle, "Add a controller")
        XCTAssertNil(withControllerOnly.manageConnectionsTitle)
        XCTAssertNil(withControllerOnly.connectionsMenu)
    }

    func testPlaySurfaceCardsKeepOneTapPlayActionPlusUnifiedTuneDestination() {
        let onScreen = ControllerFact(
            id: onScreenSlotId,
            name: "",
            link: .onScreen,
            batteryPercent: nil,
            destination: DestinationFact(id: "lr", name: "Living Room PC", health: .online)
        )
        let onScreenCard = controllerCardState(onScreen)
        XCTAssertEqual(onScreenCard.primaryAction?.action, .perform(.openGamepad))
        XCTAssertEqual(onScreenCard.primaryAction?.emphasis, .tonal)
        XCTAssertEqual(onScreenCard.configure?.page, .controller(id: onScreenSlotId))

        let ds = ControllerFact(
            id: "ds",
            name: "DualSense",
            link: .usbC,
            batteryPercent: 80,
            destination: DestinationFact(id: "lr", name: "Living Room PC", health: .online),
            surfaces: [.touchpad]
        )
        let dsCard = controllerCardState(ds)
        XCTAssertEqual(dsCard.primaryAction?.action, .perform(.openSurface(slotId: "ds", screen: .touchpad)))
        XCTAssertEqual(dsCard.primaryAction?.emphasis, .tonal)
        XCTAssertEqual(dsCard.configure?.page, .controller(id: "ds"))
    }

    func testSlotMeterFractionsAdaptAcrossPipAndProportionalModes() {
        let pips = SlotMeterState(usedByYou: 2, usedElsewhere: 1, maxSlots: 4, summary: "3 of 4", accessibilityLabel: "3 of 4")
        XCTAssertTrue(pips.usesPips)
        XCTAssertEqual(pips.yoursFraction, 0.5, accuracy: 0.001)
        XCTAssertEqual(pips.elsewhereFraction, 0.25, accuracy: 0.001)

        let bar = SlotMeterState(usedByYou: 3, usedElsewhere: 5, maxSlots: 16, summary: "8 of 16", accessibilityLabel: "8 of 16")
        XCTAssertFalse(bar.usesPips)
        XCTAssertEqual(bar.yoursFraction, 3.0 / 16.0, accuracy: 0.001)
        XCTAssertEqual(bar.elsewhereFraction, 5.0 / 16.0, accuracy: 0.001)
    }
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
