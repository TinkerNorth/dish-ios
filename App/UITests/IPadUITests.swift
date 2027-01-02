// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// The iPad through the real app: its tabs open into a sidebar, and the play
/// cover takes the iPad's own orientation, which iPadOS turns with the
/// device: on its side the gamepad fills the screen, upright it stands along
/// the bottom. An iPhone has neither, so these tests skip there.
@MainActor
final class IPadUITests: XCTestCase {

    override func setUp() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the sidebar and the iPad's turning are an iPad's")
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
    }

    func testTheSidebarListsTheFourTabs() {
        let app = ShellUI.launch(welcomeCompleted: true)
        ShellUI.openTheSidebar(in: app)
        for title in ["Home", "Controllers", "Connections", "Settings"] {
            XCTAssertTrue(ShellUI.sidebarTab(title, in: app).waitForExistence(timeout: ShellUI.patience), "\(title) is in the sidebar")
        }
        XCTAssertTrue(ShellUI.sidebarTab("Home", in: app).isSelected)
        ShellUI.sidebarTab("Settings", in: app).tap()
        let guide = ShellUI.scrolled(to: ShellUI.element("Setup guide", in: app), in: app)
        XCTAssertTrue(guide.waitForExistence(timeout: ShellUI.patience))
    }

    func testThePlayCoverOpensOnTheIPadsSideAndStandsAlongTheBottomUpright() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = ShellUI.launch(
            welcomeCompleted: true,
            extraArguments: ShellUI.withARememberedPC,
            environment: ShellUI.withARememberedPCEnvironment
        )
        ShellUI.bindTheOnScreenGamepad(in: app)
        let edit = app.buttons["Edit binding"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: ShellUI.patience))
        XCTAssertFalse(app.buttons["Open gamepad"].firstMatch.exists)
        ShellUI.scrolled(to: edit, in: app).tap()
        let open = app.buttons["Open gamepad"].firstMatch
        guard open.waitForExistence(timeout: ShellUI.patience) else {
            return XCTFail("Edit binding should offer Open gamepad")
        }
        let action = ShellUI.scrolled(to: open, in: app)
        guard action.isHittable else {
            return XCTFail("The editor's Open gamepad button should be reachable")
        }
        action.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let back = app.buttons["Back"].firstMatch
        guard back.waitForExistence(timeout: ShellUI.patience) else {
            return XCTFail("Open gamepad should present the play cover with Back. \(app.debugDescription)")
        }
        XCTAssertTrue(ShellUI.window(of: app, turns: .landscape), "the play cover opens on the iPad's side")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(ShellUI.window(of: app, turns: .portrait), "iPadOS turns the window with the device")
        XCTAssertGreaterThan(back.frame.minY, app.windows.firstMatch.frame.midY, "upright, the gamepad stands along the bottom")
    }
}
