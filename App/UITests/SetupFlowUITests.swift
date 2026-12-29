// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// The shell's critical path through the real app on the simulator, an
/// iPhone's or an iPad's: a first run rises under the welcome, Skip lands on
/// Controllers, Add a controller opens the first step, and Settings reopens
/// the guide.
@MainActor
final class SetupFlowUITests: XCTestCase {

    /// The headline names the device the test runs on.
    private static let welcomeTitle =
        "Turn your \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") into a wireless PC gamepad"
    private static let inputTitle = "How do you want to play?"
    private static let addBinding = "Add a binding"

    func testAFirstRunOpensOnTheWelcomeAndSkipLandsOnHome() {
        let app = ShellUI.launch(welcomeCompleted: false)
        XCTAssertTrue(ShellUI.element(Self.welcomeTitle, in: app).waitForExistence(timeout: ShellUI.patience))
        app.buttons["Skip"].firstMatch.tap()
        XCTAssertTrue(ShellUI.element(Self.addBinding, in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(ShellUI.tab("Home", in: app).isSelected)
    }

    func testACompletedWelcomeOpensOnTheTabs() {
        let app = ShellUI.launch(welcomeCompleted: true)
        XCTAssertTrue(ShellUI.element(Self.addBinding, in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertFalse(ShellUI.element(Self.welcomeTitle, in: app).exists)
    }

    func testAddABindingOpensTheInputStepAndSkipComesBack() {
        let app = ShellUI.launch(welcomeCompleted: true)
        XCTAssertTrue(ShellUI.element(Self.addBinding, in: app).waitForExistence(timeout: ShellUI.patience))
        ShellUI.element(Self.addBinding, in: app).tap()
        XCTAssertTrue(ShellUI.element(Self.inputTitle, in: app).waitForExistence(timeout: ShellUI.patience))
        app.buttons["Skip"].firstMatch.tap()
        XCTAssertTrue(ShellUI.element(Self.addBinding, in: app).waitForExistence(timeout: ShellUI.patience))
    }

    func testTheSetupGuideReopensTheWelcomeFromSettings() {
        let app = ShellUI.launch(welcomeCompleted: true)
        XCTAssertTrue(ShellUI.element(Self.addBinding, in: app).waitForExistence(timeout: ShellUI.patience))
        ShellUI.tab("Settings", in: app).tap()
        let guide = ShellUI.scrolled(to: ShellUI.element("Setup guide", in: app), in: app)
        XCTAssertTrue(guide.waitForExistence(timeout: ShellUI.patience))
        guide.tap()
        XCTAssertTrue(ShellUI.element(Self.welcomeTitle, in: app).waitForExistence(timeout: ShellUI.patience))
        app.buttons["Skip"].firstMatch.tap()
        XCTAssertTrue(ShellUI.tab("Settings", in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(ShellUI.tab("Settings", in: app).isSelected, "NAV-IOS-6: Skip from Settings guide returns to Settings")
    }

    /// D-88 Place 2 Controllers shows hardware-only On-screen controller card (zero Open gamepad),
    /// pushes immediate-apply ControllerPage with On-screen layout, and Bind opens EditBindingPage.
    func testControllersTabHardwareCardDetailAndEditBindingFlow() {
        let app = ShellUI.launch(welcomeCompleted: true)
        let controllersTab = ShellUI.tab("Controllers", in: app)
        XCTAssertTrue(controllersTab.waitForExistence(timeout: ShellUI.patience))
        controllersTab.tap()

        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "On-screen controller")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(app.buttons["Bind"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Open gamepad"].firstMatch.exists, "D-88 hardware ControllerCard never shows Open gamepad")

        card.tap()
        XCTAssertTrue(ShellUI.element("On-screen layout", in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(ShellUI.element("Arrange controls", in: app).exists)
        XCTAssertFalse(app.buttons["Apply"].firstMatch.exists, "ControllerPage is 100% immediate apply")

        let bindButton = app.buttons["Bind"].firstMatch
        XCTAssertTrue(bindButton.waitForExistence(timeout: ShellUI.patience))
        bindButton.tap()
        XCTAssertTrue(ShellUI.element("Controller settings", in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(ShellUI.element("Emulate as", in: app).exists)
    }
}
