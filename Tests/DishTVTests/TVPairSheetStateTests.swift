// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import XCTest

final class TVPairSheetStateTests: XCTestCase {

    func testPinPickerWrapsDigitsAdvancesAndAutoSubmitsOnFourthDrum() {
        var picker = TVPinPickerModel()
        XCTAssertEqual(picker.pinString, "0000")
        XCTAssertEqual(picker.neighbor(for: 0, offset: -1), 9)
        XCTAssertEqual(picker.neighbor(for: 0, offset: 1), 1)

        picker.stepDigit(at: 0, delta: -1)
        XCTAssertEqual(picker.digits[0], 9)
        XCTAssertNil(picker.confirmDrum(at: 0))
        XCTAssertEqual(picker.activeIndex, 1)

        picker.stepDigit(at: 1, delta: 3)
        XCTAssertNil(picker.confirmDrum(at: 1))
        XCTAssertEqual(picker.activeIndex, 2)

        picker.stepDigit(at: 2, delta: 7)
        XCTAssertNil(picker.confirmDrum(at: 2))
        XCTAssertEqual(picker.activeIndex, 3)

        picker.stepDigit(at: 3, delta: 1)
        XCTAssertEqual(picker.confirmDrum(at: 3), "9371")
    }

    func testPinPickerKeyboardDigitsAndBackspace() {
        var picker = TVPinPickerModel()
        XCTAssertNil(picker.enterKeyboardDigit(7))
        XCTAssertNil(picker.enterKeyboardDigit(3))
        picker.backspace()
        XCTAssertEqual(picker.activeIndex, 1)
        XCTAssertNil(picker.enterKeyboardDigit(3))
        XCTAssertNil(picker.enterKeyboardDigit(9))
        XCTAssertEqual(picker.enterKeyboardDigit(1), "7391")
    }

    func testPairSheetIsolatesPathAWrongPinFromPathBCountdown() {
        let server = DiscoveredServer(name: "Den PC", ip: "192.168.1.40", machineId: "den")
        let attempt = PairingAttempt(
            clientPin: "4821",
            phase: .awaiting,
            submittingPin: false,
            rejection: .wrongPin,
            rejections: 1,
            elapsedMs: 12000
        )
        let pairing = OpenPairing(server: server, attempt: attempt, requestTimeoutMs: 120_000)
        let state = tvPairSheetViewState(pairing: pairing, moonlight: nil, serverId: server.id, deviceName: "")

        guard case let .satellite(sat) = state.kind else {
            return XCTFail("Expected satellite pairing state")
        }
        XCTAssertEqual(sat.pathBCode, "4821")
        XCTAssertTrue(sat.pathBWaiting, "Path B must remain live awaiting despite Path A wrong PIN")
        XCTAssertTrue(sat.pathBStatus.contains("1:48"), "Path B countdown must remain intact, got \(sat.pathBStatus)")
        XCTAssertNotNil(sat.pathAError, "Path A error must surface cleanly")
        XCTAssertTrue(sat.pathAEnabled)
        XCTAssertTrue(sat.companionQrPayload.contains("dish://pair-relay"))
        XCTAssertTrue(sat.companionQrPayload.contains("4821"))
    }

    func testPairSheetMoonlightVendorCopyAndWebUiUrl() {
        let host = MoonlightHost(
            name: "Apollo Rig",
            address: "192.168.1.99",
            vendorKind: .apollo
        )
        let ml = OpenMoonlightPairing(host: host, pin: "6124", inFlight: true, failure: nil)
        let state = tvPairSheetViewState(pairing: nil, moonlight: ml, serverId: host.id, deviceName: "Living Room TV")

        guard case let .moonlight(view) = state.kind else {
            return XCTFail("Expected moonlight pairing state")
        }
        XCTAssertEqual(view.pin, "6124")
        XCTAssertTrue(view.prompt.contains("Apollo"))
        XCTAssertNotNil(view.webUiUrl)
        XCTAssertTrue(view.waiting)
    }

    @MainActor
    func testLocalQrCodeGeneratorProducesCrispImage() {
        let img = TVQRCodeGenerator.generate(from: "https://dish.tinkernorth.com", scale: 8)
        XCTAssertNotNil(img)
        XCTAssertGreaterThan(img?.width ?? 0, 100)
        XCTAssertNil(TVQRCodeGenerator.generate(from: "   "))
    }
}
