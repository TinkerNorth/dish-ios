// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

/// Verifies shared binding-helper and per-controller global-settings interactions
/// (`ControllerMappers+Details`, `ControllerMappers+Functions`, and leaf telemetry).
final class ControllerBindingTests: XCTestCase {

    private var samplePad: ControllerFact {
        ControllerFact(
            id: "ds",
            name: "DualSense",
            link: .usbC,
            batteryPercent: 84,
            destination: nil,
            family: .dualSense,
            emulateAs: .dualSense,
            features: SlotSwitch.allCases.map { ControllerFeatureFact(feature: $0, enabled: true) }
        )
    }

    func testGlobalSettingsOffShowsOffInSettingsAndDisablesPerControllerFunctionAndLightbar() throws {
        let forwarding = ForwardingFlags(motion: false, touchpad: true, rumble: false, lightbar: false)
        let state = controllerPageState(controllers: [samplePad], forwarding: forwarding, id: "ds")
        guard case let .pad(page) = state.content else { return XCTFail("pad state") }
        let motion = try XCTUnwrap(page.functions?.rows.first { $0.feature == SlotSwitch.motion })
        XCTAssertTrue(motion.disabledBySettings)
        XCTAssertFalse(motion.isOn)
        XCTAssertEqual(motion.status?.text, "Off in Settings")
        XCTAssertEqual(page.functions?.lightbar?.disabledBySettings, true)
        XCTAssertEqual(page.functions?.lightbar?.selection, .off)
        XCTAssertEqual(page.functions?.lightbar?.disabledReason, "Off in Settings")
        XCTAssertEqual(page.thisControllerTitle, "This controller")
        XCTAssertEqual(page.benchTitle, "Test this controller")

        let onScreen = ControllerFact(id: onScreenSlotId, name: "", link: .onScreen, batteryPercent: nil, destination: nil)
        guard case let .pad(onScreenPage) = controllerPageState(controllers: [onScreen], id: onScreenSlotId).content else {
            return XCTFail("on-screen pad state")
        }
        XCTAssertNil(onScreenPage.benchTitle)
        XCTAssertNotNil(onScreenPage.onScreenLayout)
    }

    func testApplyRowAndFailureCopyHelpersStayExact() {
        let running = applyRowState(ApplyFact(slotId: "ds", connectionId: "lr", progress: .running(.binding)), slotId: "ds")
        XCTAssertEqual(running?.text, "Applying binding…")
        XCTAssertEqual(running?.spinner, true)
        XCTAssertEqual(applyFailureText(.hostUnreachable), "The PC didn’t answer in time.")
        XCTAssertEqual(applyFailureText(.rejected), "The PC refused the controller.")
        XCTAssertEqual(applyFailureText(.padGone), "The controller left before the binding was applied.")
        XCTAssertEqual(applyFailureText(.cancelled), "Binding cancelled.")
    }

    func testLeafTelemetryHelperResolvesMatchingControllerWithoutDrivingRootPageState() {
        let reading = PadDiagnostics(controller: samplePad, rates: PadRates(reportHz: 250, motionHz: 120), reports: 30, wire: nil)
        let isolated = telemetryState(forId: "ds", controllers: [samplePad], readings: [reading])
        XCTAssertEqual(isolated?.rows.first?.value, "250 Hz")
        XCTAssertNil(telemetryState(forId: "missing", controllers: [samplePad], readings: [reading]))

        guard case let .pad(rootWithoutPads) = controllerPageState(controllers: [samplePad], id: "ds").content else {
            return XCTFail("pad state")
        }
        XCTAssertNil(rootWithoutPads.telemetry)
    }
}
