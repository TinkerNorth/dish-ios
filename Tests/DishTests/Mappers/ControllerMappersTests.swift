// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI
import XCTest
@testable import Dish

private enum PadFixture {
    static let everySwitch = SlotSwitch.allCases.map { ControllerFeatureFact(feature: $0, enabled: true) }

    static func dualSense(
        link: ControllerLink = .usbC,
        battery: Int? = 84,
        connected: Bool = true,
        supported: Bool = true,
        emulateAs: EmulatedPad = .dualSense,
        destination: DestinationFact? = nil,
        features: [ControllerFeatureFact] = everySwitch,
        motion: MotionFact = MotionFact(carries: false, status: nil)
    ) -> ControllerFact {
        ControllerFact(
            id: "pad",
            name: "DualSense",
            link: link,
            batteryPercent: battery,
            connected: connected,
            destination: destination,
            family: .dualSense,
            emulateAs: emulateAs,
            features: features,
            supported: supported,
            motion: motion
        )
    }

    static func onScreen(bound destination: DestinationFact?) -> ControllerFact {
        ControllerFact(id: onScreenSlotId, name: "", link: .onScreen, batteryPercent: nil, destination: destination)
    }

    static func page(
        _ controller: ControllerFact,
        pads: [PadDiagnostics] = [],
        forwarding: ForwardingFlags = ForwardingFlags(),
        onScreenPreferences: OnScreenPadPreferencesFact = OnScreenPadPreferencesFact()
    ) -> ControllerPadState? {
        let state = controllerPageState(
            controllers: [controller],
            pads: pads,
            forwarding: forwarding,
            onScreenPreferences: onScreenPreferences,
            id: controller.id
        )
        guard case let .pad(pad) = state.content else { return nil }
        return pad
    }

    static func reading(of controller: ControllerFact, rates: PadRates, reports: UInt64 = 100) -> PadDiagnostics {
        PadDiagnostics(controller: controller, rates: rates, reports: reports, wire: nil)
    }
}

/// Verifies the D-88 100% immediate-apply hardware `ControllerPage`:
/// status card, top Binding summary linking to `EditBindingPage`, On-screen layout
/// (5 skins + `Arrange controls`), per-controller switches + symmetric `Light bar`
/// (`Follow game`/`Off`), capabilities readout, dead zones, bench, telemetry, DB record,
/// and `Forget controller` for remembered offline pads.
final class ControllerMappersTests: XCTestCase {

    func testThePageIsTitledByThePadAndSubtitledByItsBatteryAndLink() {
        let state = controllerPageState(controllers: [PadFixture.dualSense()], id: "pad")
        XCTAssertEqual(state.title, "DualSense")
        XCTAssertEqual(state.subtitle, "84% battery · USB-C")
        let noBattery = controllerPageState(controllers: [PadFixture.dualSense(link: .bluetooth, battery: nil)], id: "pad")
        XCTAssertEqual(noBattery.subtitle, "Bluetooth")
    }

    func testTheOnScreenControllersPageExposesFiveSkinsAndPadArrange() throws {
        let prefs = OnScreenPadPreferencesFact(skin: .dualSense)
        let state = controllerPageState(
            controllers: [PadFixture.onScreen(bound: nil)],
            onScreenPreferences: prefs,
            id: onScreenSlotId
        )
        XCTAssertEqual(state.title, "On-screen controller")
        guard case let .pad(pad) = state.content else { return XCTFail("pad state") }
        let layout = try XCTUnwrap(pad.onScreenLayout)
        XCTAssertEqual(layout.sectionTitle, "On-screen layout")
        XCTAssertEqual(layout.selectedSkin, .dualSense)
        XCTAssertEqual(layout.skinOptions.map(\.skin), PadSkin.allCases)
        XCTAssertEqual(layout.arrangeTitle, "Arrange controls")
        XCTAssertNil(pad.deadZones)
        XCTAssertNil(pad.benchTitle)
        XCTAssertNil(pad.forget)
        XCTAssertNil(pad.rename)
    }

    func testTopBindingSummaryLinksToEditBindingPage() throws {
        let unbound = try XCTUnwrap(PadFixture.page(PadFixture.dualSense(destination: nil)))
        XCTAssertEqual(unbound.binding.statusText, "Not bound")
        XCTAssertEqual(unbound.binding.actionTitle, "Bind")
        XCTAssertTrue(unbound.binding.actionProminent)
        XCTAssertEqual(unbound.binding.editPage, .editBinding(controllerId: "pad", preselectedPcId: nil))

        let bound = try XCTUnwrap(PadFixture.page(
            PadFixture.dualSense(destination: DestinationFact(id: "lr", name: "Living Room PC", health: .online))
        ))
        XCTAssertEqual(bound.binding.statusText, "Streaming · Living Room PC")
        XCTAssertEqual(bound.binding.actionTitle, "Open binding")
        XCTAssertFalse(bound.binding.actionProminent)
        XCTAssertEqual(bound.binding.editPage, .editBinding(controllerId: "pad", preselectedPcId: nil))
    }

    func testRememberedOfflinePhysicalPadOffersForgetControllerAndHidesBench() throws {
        let offline = try XCTUnwrap(PadFixture.page(PadFixture.dualSense(battery: nil, connected: false)))
        XCTAssertEqual(offline.status.mark, .ring(DishTheme.muted))
        XCTAssertEqual(offline.forget?.buttonTitle, "Forget controller")
        XCTAssertEqual(offline.forget?.confirmTitle, "Forget this controller?")
        XCTAssertNil(offline.benchTitle, "cannot run live bench tests on an offline controller")
        XCTAssertEqual(offline.deadZones, "Dead zones")

        let connected = try XCTUnwrap(PadFixture.page(PadFixture.dualSense()))
        XCTAssertNil(connected.forget)
        XCTAssertEqual(connected.benchTitle, "Test this controller")
    }

    func testGoneAndLightningAndFamilyNamesRemainExact() {
        let state = controllerPageState(controllers: [], id: "pad")
        XCTAssertEqual(state.title, "Controller")
        XCTAssertEqual(state.content, .gone(message: "This controller isn’t connected to your iPhone."))

        let lightning = controllerPageState(controllers: [PadFixture.dualSense()], port: .lightning, id: "pad")
        XCTAssertEqual(lightning.subtitle, "84% battery · Lightning")
        XCTAssertEqual(
            PadFamily.allFamilies.map { padFamilyName($0) },
            ["DualSense", "DualShock 4", "Xbox Wireless", "Nintendo", "Controller"]
        )
    }
}

/// Immediate-apply hardware sections: per-controller switches, symmetric Light bar
/// picker (`Follow game`/`Off`), Steam trackpads, capabilities readout, telemetry, DB record.
final class ControllerSectionsMappersTests: XCTestCase {

    func testFunctionsSeparateSymmetricLightBarPickerFromToggleSwitches() throws {
        let functions = try XCTUnwrap(PadFixture.page(PadFixture.dualSense())?.functions)
        XCTAssertEqual(functions.title, "Functions")
        XCTAssertEqual(functions.rows.map(\.title), ["Motion", "Rumble", "Adaptive triggers", "Player LEDs", "Touchpad"])
        XCTAssertTrue(functions.rows.allSatisfy(\.isOn))

        let lightbar = try XCTUnwrap(functions.lightbar)
        XCTAssertEqual(lightbar.title, "Light bar")
        XCTAssertEqual(lightbar.selection, .followGame)
        XCTAssertEqual(lightbar.options.map(\.title), ["Follow game", "Off"])
        XCTAssertFalse(lightbar.disabledBySettings)
        XCTAssertNil(lightbar.disabledReason)

        let globalOff = try XCTUnwrap(PadFixture.page(
            PadFixture.dualSense(),
            forwarding: ForwardingFlags(motion: false, touchpad: true, rumble: true, lightbar: false)
        )?.functions)
        XCTAssertEqual(globalOff.lightbar?.selection, .off)
        XCTAssertEqual(globalOff.lightbar?.disabledBySettings, true)
        XCTAssertEqual(globalOff.lightbar?.disabledReason, "Off in Settings")
        XCTAssertEqual(globalOff.rows.first { $0.feature == .motion }?.status?.text, "Off in Settings")
    }

    func testMotionRowReadsAllGyroStatesAndFootnoteExplainsIOSAudioPolicy() throws {
        func status(_ motion: MotionFact, on: Bool = true) throws -> MotionRowStatus {
            let controller = PadFixture.dualSense(features: [ControllerFeatureFact(feature: .motion, enabled: on)], motion: motion)
            let rows = try XCTUnwrap(PadFixture.page(controller)?.functions).rows
            return try XCTUnwrap(rows.first { $0.feature == .motion }?.status)
        }
        let ok = MotionBackendStatus(sinkSupportedForType: true, backendOk: true)
        XCTAssertEqual(try status(MotionFact(carries: true, status: ok)), MotionRowStatus(text: "Motion: streaming", warns: false))
        XCTAssertEqual(try status(MotionFact(carries: false, status: nil)), MotionRowStatus(text: "Motion: not sent", warns: false))
        XCTAssertEqual(try status(MotionFact(carries: true, status: ok), on: false).text, "Motion: turned off")
        XCTAssertEqual(
            try status(MotionFact(carries: true, status: MotionBackendStatus(sinkSupportedForType: false, backendOk: true))),
            MotionRowStatus(text: "Motion: host can’t receive", warns: true)
        )
        XCTAssertEqual(
            try status(MotionFact(carries: true, status: MotionBackendStatus(sinkSupportedForType: true, backendOk: false))),
            MotionRowStatus(text: "Motion: server can’t deliver", warns: true)
        )
        XCTAssertEqual(
            try XCTUnwrap(PadFixture.page(PadFixture.dualSense())).footnote,
            "Microphone and controller speaker aren’t open to apps on iOS, so Dish leaves them out."
        )
    }

    func testHardwareCapabilitiesReadoutAndTelemetryAndSteamTrackpadsAndRecord() throws {
        let pad = PadFixture.dualSense()
        let reading = PadFixture.reading(of: pad, rates: PadRates(reportHz: 500, motionHz: 250, touchHz: 120))
        let page = try XCTUnwrap(PadFixture.page(pad, pads: [reading]))
        XCTAssertEqual(
            page.hardwareCapabilities.items.map(\.label),
            ["Motion", "Touchpad", "Rumble", "Adaptive triggers", "Light bar"]
        )
        XCTAssertEqual(page.telemetry?.rows.map(\.value), ["500 Hz", "250 Hz", "120 Hz"])

        let trackpads = TrackpadsFact(choices: [.stick, .pad, .off], pick: .stick)
        let steam = ControllerFact(
            id: "ble:pad",
            name: "Valve Steam Controller (2026, Bluetooth)",
            link: .bluetooth,
            batteryPercent: nil,
            destination: nil,
            features: [ControllerFeatureFact(feature: .motion, enabled: true)],
            trackpads: trackpads,
            source: .bluetooth(vendorId: 0x28DE, productId: 0x1303),
            record: ControllerRecordFact(id: "valve-steam-controller-2026-bluetooth", verification: .verified)
        )
        let strings = ControllerStrings(
            tables: ["en": ["controller.valve-steam-controller-2026-bluetooth.name": "Valve Steam Controller (2026, Bluetooth)"]]
        )
        guard case let .pad(steamPage) = controllerPageState(controllers: [steam], strings: strings, id: steam.id).content else {
            return XCTFail("steam pad state")
        }
        XCTAssertEqual(steamPage.functions?.trackpads?.selection, .stick)
        XCTAssertEqual(steamPage.record?.chip?.text, "Verified")
    }
}

private extension PadFamily {
    static let allFamilies: [PadFamily] = [.dualSense, .dualShock4, .xbox, .nintendo, .other]
}
