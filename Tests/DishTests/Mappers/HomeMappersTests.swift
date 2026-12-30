// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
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
        XCTAssertEqual(phone.bindingsTitle, "Active bindings")
        XCTAssertNil(phone.addBindingTitle, "An empty Home hides the trailing Add a binding action")
        XCTAssertNotNil(phone.emptyBindings)
        XCTAssertEqual(phone.emptyBindings?.title, "No active bindings")
        XCTAssertEqual(phone.emptyBindings?.addTitle, "Add a binding")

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

    func testOnlyUnboundHardwareAppearsAndConnectedCardsComeFirst() {
        let den = sampleSatellite(id: "den", name: "Den PC", protocolVersion: 5, mouseControlGranted: true)
        let onScreen = ControllerFact(id: onScreenSlotId, name: "", link: .onScreen, batteryPercent: nil, destination: nil)
        let connected = ControllerFact(id: "ds", name: "DualSense", link: .usbC, batteryPercent: 84, destination: nil)
        let away = ControllerFact(id: "off", name: "DualSense", link: .usbC, batteryPercent: nil, connected: false, destination: nil)
        let empty = home([onScreen], paired: [], found: [den])
        XCTAssertNotNil(empty.emptyBindings)
        XCTAssertNil(empty.addBindingTitle)
        XCTAssertTrue(empty.connectionCards.isEmpty)
        let available = home([away, onScreen, connected], paired: [den])
        XCTAssertNil(available.emptyBindings)
        XCTAssertEqual(available.addBindingTitle, "Add a binding")
        XCTAssertEqual(available.titleDisplayMode, .inlineLarge)
        XCTAssertEqual(available.controllerCards, [controllerCardState(connected), controllerCardState(away)])
        XCTAssertEqual(available.connectionCards.map(\.id), ["den"])
        XCTAssertEqual(available.controllersTitle, "Available controllers")
        XCTAssertEqual(available.connectionsTitle, "Available connections")
        XCTAssertEqual(home([], paired: [den]).addBindingTitle, "Add a binding")
        XCTAssertEqual(home([away], paired: []).addBindingTitle, "Add a binding")
    }

    func testActiveCountIgnoresForeignSlotsAndPausedBindingsAndOnlyHidesLiveFullPCs() {
        let two = pc("two", ["a", "b"])
        let one = pc("one", ["c", "d"])
        let idle = pc("idle", [], other: 3)
        let ready = pc("ready", [], online: false, ready: true)
        let offline = pc("offline", ["z"], other: 3, online: false)
        let full = pc("full", ["e"], other: 3)
        let pads = [bound("a", two), bound("b", two), bound("c", one), bound("d", one, connected: false), bound("e", full)]
        let state = home(pads, paired: [offline, idle, one, ready, full, two])
        XCTAssertEqual(state.bindingCards.map(\.id), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(state.bindingCards[3].ratesValue, "Paused")
        XCTAssertEqual(state.connectionCards.map(\.id), ["two", "one", "idle", "ready", "offline"])
        XCTAssertTrue(state.controllerCards.isEmpty)
        XCTAssertNotNil(home([], paired: [full]).emptyBindings)
    }

    private func home(_ pads: [ControllerFact], paired: [ConnectionFact], found: [ConnectionFact] = []) -> HomePageState {
        homePageState(
            controllers: ControllersFacts(controllers: pads, apply: nil, port: .usbC),
            connections: ConnectionsFacts(paired: paired, found: found, scanning: false, localNetwork: .allowed, now: .distantPast)
        )
    }

    private func pc(_ id: String, _ slots: [String], other: Int = 0, online: Bool = true, ready: Bool = false) -> ConnectionFact {
        ConnectionFact(
            id: id,
            name: id,
            address: id,
            kind: .satellite,
            state: online ? .online(latencyMs: 5, controllers: slots.count) : .offline(lastSeen: nil),
            boundControllerIds: slots,
            maxControllers: 4,
            otherSlots: other,
            ready: ready
        )
    }

    private func bound(_ id: String, _ pc: ConnectionFact, connected: Bool = true) -> ControllerFact {
        ControllerFact(
            id: id,
            name: id,
            link: .usbC,
            batteryPercent: nil,
            connected: connected,
            destination: DestinationFact(id: pc.id, name: pc.name, health: .online)
        )
    }

    func testHomeSurfacesOfflineCellularAndDeniedLocalNetwork() {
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
            settingsURL: URL(string: "app-settings:")
        )
        XCTAssertNotNil(denied.denied)
        XCTAssertFalse(denied.canRefresh)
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

    func testHomeShowsPlaySectionFirstOnlyForPCsWithRememberedScreenGrant() {
        let den = sampleSatellite(id: "den", name: "Den PC", protocolVersion: 6, mouseControlGranted: true)
        let office = sampleSatellite(id: "office", name: "Office PC", protocolVersion: 6, mouseControlGranted: true)
        let homeCards = HomePlayCardsFacts(pcs: [
            PcScreenFact(
                id: "den",
                pcName: "Den PC",
                linkState: .connected,
                showsPlayCard: true,
                screenCapabilityPresent: true,
                screenSupported: true,
                screenGranted: true
            ),
            PcScreenFact(
                id: "office",
                pcName: "Office PC",
                linkState: .connected,
                showsPlayCard: false,
                screenCapabilityPresent: true,
                screenSupported: true,
                screenGranted: false
            )
        ])
        let state = homePageState(
            controllers: ControllersFacts(controllers: [], apply: nil, port: .usbC),
            connections: ConnectionsFacts(paired: [den, office], found: [], scanning: false, localNetwork: .allowed, now: .distantPast),
            homeCards: homeCards
        )
        XCTAssertEqual(state.playTitle, "Play")
        XCTAssertEqual(state.playCards.map(\.id), ["den"])
        XCTAssertNil(state.emptyBindings)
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
