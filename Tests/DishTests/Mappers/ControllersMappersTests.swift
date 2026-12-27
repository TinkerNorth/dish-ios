// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI
import XCTest
@testable import Dish

private enum ControllerFixture {
    static let dualSenseFeatures = SlotSwitch.allCases.map { ControllerFeatureFact(feature: $0, enabled: true) }

    static func pad(
        id: String = "pad",
        name: String = "DualSense",
        link: ControllerLink = .usbC,
        battery: Int? = 84,
        connected: Bool = true,
        destination: DestinationFact? = DestinationFact(id: "lr", name: "Living Room PC", health: .online),
        features: [ControllerFeatureFact] = dualSenseFeatures,
        supported: Bool = true
    ) -> ControllerFact {
        ControllerFact(
            id: id,
            name: name,
            link: link,
            batteryPercent: battery,
            connected: connected,
            destination: destination,
            family: .dualSense,
            features: features,
            supported: supported
        )
    }
}

/// Verifies D-88 Place 2 hardware-focused `ControllersPage` & `ControllerCardView`:
/// hardware status ONLY (`Connected`, `Can't be read`, `Not connected`),
/// 2 hardware facts (`Supports` monochrome glyphs max 5 on iOS / `Sticks & buttons`
/// + `Binding` V-14 finite-first), hardware/nav action bar ONLY (`Bind` / `Open binding`,
/// zero `Open gamepad`), collapsing on C13 and unbound C15.
final class ControllersMappersTests: XCTestCase {

    func testHardwareStatusShowsOnlyConnectedCantBeReadOrNotConnected() {
        let connected = controllerCardState(ControllerFixture.pad())
        XCTAssertEqual(connected.mark, .ring(DishTheme.primary))
        XCTAssertEqual(connected.statusText, "Connected")

        let cantRead = controllerCardState(ControllerFixture.pad(destination: nil, supported: false))
        XCTAssertEqual(cantRead.mark, .cross(DishTheme.error))
        XCTAssertEqual(cantRead.statusText, "Can’t be read")
        XCTAssertFalse(cantRead.hasActionBar)
        XCTAssertNil(cantRead.page)
        XCTAssertTrue(cantRead.facts.capabilities.isEmpty)
        XCTAssertEqual(cantRead.facts.fallbackSupportsText, "Sticks & buttons")

        let offline = controllerCardState(ControllerFixture.pad(connected: false, destination: nil))
        XCTAssertEqual(offline.mark, .ring(DishTheme.muted))
        XCTAssertEqual(offline.statusText, "Not connected")
        XCTAssertNil(offline.battery)
        XCTAssertFalse(offline.hasActionBar, "offline unbound C15 collapses its action bar")
        XCTAssertEqual(offline.page, .controller(id: "pad"))
    }

    func testSupportsStripListsCanonicalIOSCapabilitiesAndNeverMicOrSpeaker() {
        let dsCard = controllerCardState(ControllerFixture.pad())
        XCTAssertEqual(dsCard.facts.supportsLabel, "Supports")
        XCTAssertEqual(
            dsCard.facts.capabilities.map(\.label),
            ["Motion", "Touchpad", "Rumble", "Adaptive triggers", "Light bar"]
        )
        XCTAssertEqual(
            dsCard.facts.supportsAccessibilityLabel,
            "Supports: Motion, Touchpad, Rumble, Adaptive triggers, Light bar"
        )

        let plain = controllerCardState(ControllerFixture.pad(features: []))
        XCTAssertTrue(plain.facts.capabilities.isEmpty)
        XCTAssertEqual(plain.facts.supportsAccessibilityLabel, "Supports: Sticks & buttons")
    }

    func testBindingFactIsFiniteFirstAcrossNotBoundStreamingWaitingAndChecking() {
        let unbound = controllerCardState(ControllerFixture.pad(destination: nil))
        XCTAssertEqual(unbound.facts.bindingLabel, "Binding")
        XCTAssertEqual(unbound.facts.bindingValue, "Not bound")
        XCTAssertNil(unbound.facts.bindingMark)

        let streaming = controllerCardState(ControllerFixture.pad())
        XCTAssertEqual(streaming.facts.bindingValue, "Streaming · Living Room PC")
        XCTAssertEqual(streaming.facts.bindingMark, .dot(DishTheme.success))

        let waiting = controllerCardState(ControllerFixture.pad(
            destination: DestinationFact(id: "lr", name: "Living Room PC", health: .lost)
        ))
        XCTAssertEqual(waiting.facts.bindingValue, "Waiting · Living Room PC")
        XCTAssertEqual(waiting.facts.bindingMark, .ring(DishTheme.muted))

        let offlineBound = controllerCardState(ControllerFixture.pad(connected: false))
        XCTAssertEqual(offlineBound.facts.bindingValue, "Waiting · Living Room PC")
        XCTAssertNil(offlineBound.action, "offline C15 controller card collapses action bar cleanly")
        XCTAssertFalse(offlineBound.hasActionBar)

        let checking = controllerCardState(ControllerFixture.pad(
            destination: DestinationFact(id: "lr", name: "Living Room PC", health: .connecting)
        ))
        XCTAssertEqual(checking.facts.bindingValue, "Checking… · Living Room PC")
        XCTAssertEqual(checking.facts.bindingMark, .busy)
    }

    func testActionBarOffersOnlyBindOrOpenBindingAndNeverOpenGamepad() {
        let unbound = controllerCardState(ControllerFixture.pad(destination: nil))
        XCTAssertEqual(unbound.action?.title, "Bind")
        XCTAssertEqual(unbound.action?.emphasis, .prominent)
        XCTAssertEqual(unbound.action?.page, .editBinding(controllerId: "pad", preselectedPcId: nil))

        let boundOnScreen = controllerCardState(ControllerFixture.pad(
            id: onScreenSlotId,
            name: "",
            link: .onScreen,
            battery: nil,
            destination: DestinationFact(id: "lr", name: "Living Room PC", health: .online)
        ))
        XCTAssertEqual(boundOnScreen.name, "On-screen controller")
        XCTAssertEqual(boundOnScreen.detail, "This phone")
        XCTAssertEqual(
            boundOnScreen.action?.title,
            "Open binding",
            "bound On-screen ControllerCard offers Open binding, never Open gamepad"
        )
        XCTAssertEqual(boundOnScreen.action?.emphasis, .tonal)
        XCTAssertEqual(boundOnScreen.action?.page, .editBinding(controllerId: onScreenSlotId, preselectedPcId: nil))
        XCTAssertEqual(boundOnScreen.page, .controller(id: onScreenSlotId))
    }

    func testThreeGroupContextMenuUsesHardwareAndBindingNavigationOnly() {
        let boundMenu = controllerRowActions(ControllerFixture.pad(), paired: [])
        XCTAssertEqual(boundMenu.open.map(\.title), ["Open"])
        XCTAssertEqual(boundMenu.actions.map(\.title), ["Open binding"])
        XCTAssertEqual(boundMenu.destructive.map(\.title), ["Unbind"])

        let unboundMenu = controllerRowActions(ControllerFixture.pad(destination: nil), paired: [])
        XCTAssertEqual(unboundMenu.open.map(\.title), ["Open"])
        XCTAssertEqual(unboundMenu.actions.map(\.title), ["Bind"])
        XCTAssertTrue(unboundMenu.destructive.isEmpty)

        let offlineUnbound = controllerRowActions(ControllerFixture.pad(connected: false, destination: nil), paired: [])
        XCTAssertEqual(offlineUnbound.open.map(\.title), ["Open"])
        XCTAssertTrue(offlineUnbound.actions.isEmpty)
        XCTAssertTrue(offlineUnbound.destructive.isEmpty)

        let unsupported = controllerRowActions(ControllerFixture.pad(destination: nil, supported: false), paired: [])
        XCTAssertEqual(unsupported, .none)
    }

    func testControllerCardCarriesD71StreamingVsIdleUnbindControlAndLowBatteryColor() {
        let streamingCard = controllerCardState(ControllerFixture.pad(battery: 15))
        XCTAssertEqual(streamingCard.batteryColor, DishTheme.error)
        XCTAssertEqual(streamingCard.unbind?.isStreaming, true)
        XCTAssertEqual(streamingCard.unbind?.confirmTitle, "Stop streaming and unbind?")

        let lostCard = controllerCardState(
            ControllerFixture.pad(battery: 16, destination: DestinationFact(id: "lr", name: "Living Room PC", health: .lost))
        )
        XCTAssertEqual(lostCard.batteryColor, DishTheme.muted)
        XCTAssertEqual(lostCard.unbind?.isStreaming, false)
        XCTAssertEqual(lostCard.unbind?.undoTitle, "Undo")

        XCTAssertNil(controllerCardState(ControllerFixture.pad(destination: nil)).unbind)
    }

    func testControllersPageShowsAdapterNoteOnLightningWhenNoPhysicalPadListed() {
        let onScreen = ControllerFixture.pad(id: onScreenSlotId, name: "", link: .onScreen, battery: nil, destination: nil)
        let noPad = controllersPageState(controllers: [onScreen], port: .lightning)
        XCTAssertEqual(noPad.adapter, adapterNote(port: .lightning))
        XCTAssertEqual(noPad.hints.add, hintState(.addController, port: .lightning))
        XCTAssertNil(controllersPageState(controllers: [onScreen]).adapter)
        XCTAssertNil(controllersPageState(controllers: [ControllerFixture.pad(), onScreen], port: .lightning).adapter)
    }

    func testBindableConnectionHelpersRemainExact() {
        XCTAssertTrue(isBindable(.online(latencyMs: 4, controllers: 1)))
        XCTAssertTrue(isBindable(.unsteady(latencyMs: 40, controllers: 1)))
        XCTAssertFalse(isBindable(.connecting))
        XCTAssertFalse(isBindable(.offline(lastSeen: nil)))
        XCTAssertFalse(isBindable(.needsPairing))
    }
}
