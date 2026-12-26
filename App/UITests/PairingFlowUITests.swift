// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// Critical-flow pairing continuity UI tests against a real loopback Satellite
/// on iPhone and iPad: discovery -> Found (never prematurely Paired) -> 4-digit
/// code survives sheet dismissal & wrong Path A PIN -> approval promotes PC to
/// Paired + Online; Re-pair from PcDetailPage keeps inline code banner visible
/// and Try again mints a strictly fresh 4-digit PIN.
@MainActor
final class PairingFlowUITests: XCTestCase {

    private var satellite: LoopbackSatellite?

    override func tearDown() async throws {
        satellite?.stop()
        satellite = nil
    }

    func testDiscoverPairWrongPinAndApproveMovesPcFromFoundToPaired() throws {
        let sat = LoopbackSatellite(prePairedKeyHex: nil)
        try sat.start()
        satellite = sat

        let app = launchOnConnections(sat: sat, remembered: false)
        XCTAssertTrue(ShellUI.element("Found on network", in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(ShellUI.element("Living Room PC", in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertFalse(ShellUI.element("Paired", in: app).exists, "Unpaired PC must stay in Found, never Paired")

        tapPairAndVerifyCode(in: app, sat: sat)
        verifyDismissAndReopenPreservesCodeAndFoundPlacement(in: app, sat: sat)
        verifyWrongPathAPinKeepsPathBAlive(in: app)

        sat.approveClientPin()
        XCTAssertTrue(app.staticTexts["pair.clientPin"].waitForNonExistence(timeout: ShellUI.patience))
        XCTAssertTrue(ShellUI.element("Paired", in: app).waitForExistence(timeout: ShellUI.patience))
        let pairedRow = app.buttons["connections.pc.\(sat.serverId)"].firstMatch
        XCTAssertTrue(pairedRow.waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(ShellUI.element(startingWith: "Online", in: app).waitForExistence(timeout: ShellUI.patience))
    }

    func testRePairOnPcDetailShowsInlineBannerAndTryAgainMintsFreshPin() throws {
        let sat = LoopbackSatellite(prePairedKeyHex: String(repeating: "ab", count: 32))
        try sat.start()
        satellite = sat

        let app = launchOnConnections(sat: sat, remembered: true)
        let pcRow = app.buttons["connections.pc.\(sat.serverId)"].firstMatch
        XCTAssertTrue(pcRow.waitForExistence(timeout: ShellUI.patience))
        pcRow.tap()

        let repair = ShellUI.scrolled(to: app.buttons["Re-pair"].firstMatch, in: app)
        XCTAssertTrue(repair.waitForExistence(timeout: ShellUI.patience))
        repair.tap()

        let firstPin = readClientPin(in: app)
        collapsePairSheetInteractively(in: app)
        XCTAssertTrue(app.staticTexts["pair.clientPin"].waitForNonExistence(timeout: ShellUI.patience))

        let inlinePin = app.staticTexts["pcDetail.activePairingPin"].firstMatch
        for _ in 0 ..< 3 where !inlinePin.exists {
            app.swipeDown()
        }
        XCTAssertTrue(inlinePin.waitForExistence(timeout: ShellUI.patience))
        XCTAssertEqual(inlinePin.label, firstPin, "Dismissing PairSheet must keep the live code visible in PcDetail")

        let showCode = app.buttons["Show code"].firstMatch
        XCTAssertTrue(showCode.waitForExistence(timeout: ShellUI.patience))
        showCode.tap()
        XCTAssertEqual(readClientPin(in: app), firstPin)

        sat.declineClientPin()
        let tryAgain = app.buttons["Try again"].firstMatch
        XCTAssertTrue(tryAgain.waitForExistence(timeout: ShellUI.patience))
        tryAgain.tap()

        let pinChanged = NSPredicate { _, _ in
            let current = app.staticTexts["pair.clientPin"].firstMatch.label
            return current.count == 4 && current.allSatisfy(\.isASCII) && current.allSatisfy(\.isNumber) && current != firstPin
        }
        let changed = XCTNSPredicateExpectation(predicate: pinChanged, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [changed], timeout: ShellUI.patience), .completed, "Try again must mint a fresh PIN")

        sat.approveClientPin()
        XCTAssertTrue(app.staticTexts["pair.clientPin"].waitForNonExistence(timeout: ShellUI.patience))
        XCTAssertTrue(app.staticTexts["pcDetail.activePairingPin"].waitForNonExistence(timeout: ShellUI.patience))
    }

    // MARK: - Helpers

    private func launchOnConnections(sat: LoopbackSatellite, remembered: Bool) -> XCUIApplication {
        var env = ["DISH_UI_TEST_SATELLITES": sat.discoveredServerJSON()]
        if remembered {
            env["DISH_UI_TEST_REMEMBERED_WIFI"] = sat.rememberedListJSON()
            env["DISH_UI_TEST_PAIRING_KEYS"] = sat.pairingKeysJSON()
        }
        let app = ShellUI.launch(welcomeCompleted: true, localNetworkPrimed: true, environment: env)
        let connections = ShellUI.tab("Connections", in: app)
        XCTAssertTrue(connections.waitForExistence(timeout: ShellUI.patience))
        connections.tap()
        return app
    }

    private func tapPairAndVerifyCode(in app: XCUIApplication, sat: LoopbackSatellite) {
        let pairButton = app.buttons["Pair"].firstMatch
        XCTAssertTrue(pairButton.waitForExistence(timeout: ShellUI.patience))
        pairButton.tap()
        let displayedPin = readClientPin(in: app)
        XCTAssertTrue(ShellUI.element(startingWith: "Waiting · ", in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertEqual(displayedPin, sat.lastClientPin, "Displayed Path B code must match the code sent to Satellite")
    }

    private func verifyDismissAndReopenPreservesCodeAndFoundPlacement(in app: XCUIApplication, sat: LoopbackSatellite) {
        let originalPin = readClientPin(in: app)
        collapsePairSheetInteractively(in: app)
        XCTAssertTrue(app.staticTexts["pair.clientPin"].waitForNonExistence(timeout: ShellUI.patience))
        XCTAssertFalse(ShellUI.element("Paired", in: app).exists, "PC must stay in Found while pairing is pending")
        XCTAssertTrue(ShellUI.element(startingWith: "Pairing… · \(originalPin)", in: app).waitForExistence(timeout: ShellUI.patience))

        let showCode = app.buttons["Show code"].firstMatch
        XCTAssertTrue(showCode.waitForExistence(timeout: ShellUI.patience))
        showCode.tap()
        XCTAssertEqual(readClientPin(in: app), originalPin, "Reopening Show code must preserve the active PIN")
        XCTAssertEqual(sat.lastClientPin, originalPin)
    }

    private func collapsePairSheetInteractively(in app: XCUIApplication) {
        if UIDevice.current.userInterfaceIdiom == .pad {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        } else {
            let navBar = app.navigationBars["Pair with Living Room PC"].firstMatch
            XCTAssertTrue(navBar.waitForExistence(timeout: ShellUI.patience))
            let start = navBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = start.withOffset(CGVector(dx: 0, dy: 520))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
    }

    private func verifyWrongPathAPinKeepsPathBAlive(in app: XCUIApplication) {
        let expectedPin = readClientPin(in: app)
        let pinField = app.textFields["pair.pinField"].firstMatch
        XCTAssertTrue(pinField.waitForExistence(timeout: ShellUI.patience))
        pinField.tap()
        pinField.typeText("0000")

        let rejected = ShellUI.element(startingWith: "That PIN wasn’t accepted.", in: app)
        XCTAssertTrue(rejected.waitForExistence(timeout: ShellUI.patience))
        XCTAssertEqual(app.staticTexts["pair.clientPin"].firstMatch.label, expectedPin)
        XCTAssertTrue(ShellUI.element(startingWith: "Waiting · ", in: app).exists, "Wrong Path A PIN must not kill Path B countdown")
    }

    private func readClientPin(in app: XCUIApplication) -> String {
        let pin = app.staticTexts["pair.clientPin"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: ShellUI.patience), "PairSheet must render the 4-digit client PIN")
        let digits = pin.label
        XCTAssertEqual(digits.count, 4, "Path B client PIN must be 4 digits, got '\(digits)'")
        XCTAssertTrue(digits.allSatisfy { $0.isASCII && $0.isNumber })
        return digits
    }
}
