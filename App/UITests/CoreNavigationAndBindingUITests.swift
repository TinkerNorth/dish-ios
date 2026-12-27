// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// Core end-to-end navigation, binding, and settings persistence flows across
/// every tab on iPhone and iPad (including iPad sidebar navigation).
@MainActor
final class CoreNavigationAndBindingUITests: XCTestCase {

    private static let emptyList = ShellUI.plistData("[]")

    private var satellite: LoopbackSatellite?

    override func tearDown() async throws {
        satellite?.stop()
        satellite = nil
    }

    func testFullTabNavigationBindingEditAndSettingsPersistence() throws {
        let sat = LoopbackSatellite(prePairedKeyHex: String(repeating: "ab", count: 32))
        try sat.start()
        satellite = sat

        let extra = [
            "-wifi_list", ShellUI.plistData(sat.rememberedListJSON()),
            "-wifi_binding_list", Self.emptyList,
            "-moonlight_binding_list", Self.emptyList,
            "-moonlight_host_list", Self.emptyList
        ]
        let env = [
            "DISH_UI_TEST_SATELLITES": sat.discoveredServerJSON(),
            "DISH_UI_TEST_PAIRING_KEYS": sat.pairingKeysJSON()
        ]
        let app = ShellUI.launch(welcomeCompleted: true, localNetworkPrimed: true, extraArguments: extra, environment: env)

        walkAllTabs(in: app, sat: sat)
        bindOnScreenGamepadAndInspectEditor(in: app, pcName: sat.name)
        verifySettingsSwitchPersistsAcrossTabs(in: app)
    }

    // MARK: - Steps

    private func walkAllTabs(in app: XCUIApplication, sat: LoopbackSatellite) {
        if UIDevice.current.userInterfaceIdiom == .pad {
            tapIPadSidebarTab("Controllers", in: app)
            XCTAssertTrue(ShellUI.element(startingWith: "On-screen controller", in: app).waitForExistence(timeout: ShellUI.patience))
            tapIPadSidebarTab("Connections", in: app)
            XCTAssertTrue(app.buttons["connections.pc.\(sat.serverId)"].firstMatch.waitForExistence(timeout: ShellUI.patience))
            tapIPadSidebarTab("Settings", in: app)
            XCTAssertTrue(ShellUI.element("Forwarded features", in: app).waitForExistence(timeout: ShellUI.patience))
            tapIPadSidebarTab("Home", in: app)
        } else {
            ShellUI.tab("Controllers", in: app).tap()
            XCTAssertTrue(ShellUI.element(startingWith: "On-screen controller", in: app).waitForExistence(timeout: ShellUI.patience))
            ShellUI.tab("Connections", in: app).tap()
            XCTAssertTrue(app.buttons["connections.pc.\(sat.serverId)"].firstMatch.waitForExistence(timeout: ShellUI.patience))
            ShellUI.tab("Settings", in: app).tap()
            XCTAssertTrue(ShellUI.element("Forwarded features", in: app).waitForExistence(timeout: ShellUI.patience))
            ShellUI.tab("Home", in: app).tap()
        }
        XCTAssertTrue(app.buttons["home.addBinding"].firstMatch.waitForExistence(timeout: ShellUI.patience))
    }

    private func tapIPadSidebarTab(_ title: String, in app: XCUIApplication) {
        let cell = ShellUI.sidebarTab(title, in: app)
        if !cell.exists {
            let toggle = app.buttons.matching(NSPredicate(format: "label == %@", "Toggle sidebar")).firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: ShellUI.patience))
            toggle.tap()
        }
        XCTAssertTrue(cell.waitForExistence(timeout: ShellUI.patience), "Sidebar tab \(title) should exist")
        cell.tap()
    }

    private func bindOnScreenGamepadAndInspectEditor(in app: XCUIApplication, pcName: String) {
        app.buttons["home.addBinding"].firstMatch.tap()
        XCTAssertTrue(ShellUI.element("How do you want to play?", in: app).waitForExistence(timeout: ShellUI.patience))
        ShellUI.scrolled(to: app.staticTexts["On-screen gamepad"].firstMatch, in: app).tap()

        XCTAssertTrue(ShellUI.element("Pick your PC", in: app).waitForExistence(timeout: ShellUI.patience))
        let pc = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(pcName), Paired")).firstMatch
        XCTAssertTrue(pc.waitForExistence(timeout: ShellUI.patience))
        pc.tap()

        XCTAssertTrue(ShellUI.element("Binding · 3 of 3", in: app).waitForExistence(timeout: ShellUI.patience))
        let bind = app.buttons.matching(NSPredicate(format: "label == %@", "Bind")).allElementsBoundByIndex.last(where: \.isHittable)
            ?? app.buttons["Bind"].firstMatch
        bind.tap()
        XCTAssertTrue(app.navigationBars["Set up Dish"].waitForNonExistence(timeout: ShellUI.patience))

        let edit = ShellUI.scrolled(to: app.buttons["Edit binding"].firstMatch, in: app)
        XCTAssertTrue(edit.waitForExistence(timeout: ShellUI.patience))
        edit.tap()
        XCTAssertTrue(ShellUI.element("Controller settings", in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(ShellUI.element("Emulate as", in: app).exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(
            ShellUI.element("Controller settings", in: app).waitForNonExistence(timeout: ShellUI.patience),
            "Back should leave Controller settings"
        )
        XCTAssertTrue(
            app.buttons["home.addBinding"].firstMatch.waitForExistence(timeout: ShellUI.patience),
            "Home should be active after leaving Controller settings"
        )
    }

    private func verifySettingsSwitchPersistsAcrossTabs(in app: XCUIApplication) {
        openSettingsTab(in: app)
        let rumble = ShellUI.scrolledIntoViewport(
            app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "Rumble")).firstMatch,
            in: app
        )
        XCTAssertTrue(rumble.waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(ShellUI.hasVisibleFrame(rumble, in: app), "Rumble switch should have a visible frame in Settings")
        XCTAssertEqual(rumble.value as? String, "1")
        let trailing = rumble.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
        trailing.withOffset(CGVector(dx: -40, dy: 0)).press(forDuration: 0.5)
        XCTAssertTrue(ShellUI.settles(rumble, to: "0"))

        selectTab("Home", in: app)
        XCTAssertTrue(
            app.buttons["home.addBinding"].firstMatch.waitForExistence(timeout: ShellUI.patience),
            "Home tab should appear before switching back to Settings"
        )
        openSettingsTab(in: app)
        let rumbleAgain = ShellUI.scrolledIntoViewport(
            app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "Rumble")).firstMatch,
            in: app
        )
        XCTAssertTrue(rumbleAgain.waitForExistence(timeout: ShellUI.patience))
        XCTAssertEqual(rumbleAgain.value as? String, "0", "Settings change must persist across tab transitions")
    }

    private func openSettingsTab(in app: XCUIApplication) {
        selectTab("Settings", in: app)
        XCTAssertTrue(
            app.navigationBars["Settings"].firstMatch.waitForExistence(timeout: ShellUI.patience),
            "Settings navigation bar should appear"
        )
        XCTAssertTrue(
            ShellUI.element("Forwarded features", in: app).waitForExistence(timeout: ShellUI.patience),
            "Forwarded features section should appear in Settings"
        )
    }

    private func selectTab(_ title: String, in app: XCUIApplication) {
        if UIDevice.current.userInterfaceIdiom == .pad {
            let sidebarCell = ShellUI.sidebarTab(title, in: app)
            if sidebarCell.exists, ShellUI.hasVisibleFrame(sidebarCell, in: app) {
                sidebarCell.tap()
                return
            }
        }
        let tabButton = ShellUI.tab(title, in: app)
        XCTAssertTrue(tabButton.waitForExistence(timeout: ShellUI.patience))
        tabButton.tap()
    }
}
