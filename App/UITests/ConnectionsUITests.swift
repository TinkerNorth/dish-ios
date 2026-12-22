// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// The Connections tab through the real app on the simulator: the "+" on its
/// toolbar opens the Add a PC by address sheet and Cancel lowers it, a swipe
/// on a paired PC's row reveals Forget This PC, the tab scans as it opens
/// only once the Local Network primer was seen, and the empty page takes a
/// pull (an iPad's column a Scan) to refresh. The hints are off, so no
/// popover covers what a test taps. A scan shows "Searching" for a few
/// seconds, which a slow runner looks for too late, so a scan is read where
/// it leaves a mark: Diagnostics lists the Local Network as not asked yet
/// until a browse ran, and as allowed once one did, since the simulator
/// enforces no permission.
@MainActor
final class ConnectionsUITests: XCTestCase {

    private static let customConnection = "Custom connection"
    private static let scanAgain = "Scan again"
    private static let addressExample = "192.168.1.50"
    private static let noPCsFoundYet = "No PCs found yet"
    private static let localNetworkNotAsked = "Not asked yet"
    private static let localNetworkAllowed = "Allowed"

    /// The Connections tab, wherever the device draws its tabs, with the
    /// primer unseen unless a test says so.
    private func launchOnConnections(primed: Bool = false, _ extraArguments: [String] = []) -> XCUIApplication {
        let app = ShellUI.launch(welcomeCompleted: true, localNetworkPrimed: primed, extraArguments: extraArguments)
        let connections = ShellUI.tab("Connections", in: app)
        XCTAssertTrue(connections.waitForExistence(timeout: ShellUI.patience))
        connections.tap()
        return app
    }

    /// The scanned Connections page, once drawn: either the empty canvas when
    /// no PC answers (CI) or `Found on network` when a real LAN host answers.
    private func scannedPage(of app: XCUIApplication) -> XCUIElement {
        let predicate = NSPredicate(
            format: "label == %@ OR label == %@ OR label == %@",
            Self.noPCsFoundYet,
            "Looking for PCs on your network…",
            "Found on network"
        )
        let page = app.staticTexts.matching(predicate).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: ShellUI.patience), "Connections finished drawing after scan")
        return page
    }

    /// The Local Network's status as Diagnostics lists it, opened from
    /// Settings: where a finished scan leaves its mark.
    private func localNetworkOnDiagnostics(_ status: String, in app: XCUIApplication) -> XCUIElement {
        ShellUI.openDiagnostics(in: app)
        return app.staticTexts[status].firstMatch
    }

    /// iOS asks about the Local Network when Dish first browses, so the
    /// tab's own scan waits for the setup primer that explains why: opened
    /// first (the primer pinned unseen, whatever an earlier test's Scan left
    /// in the defaults), the tab shows its empty page and looks for nothing,
    /// and the Local Network stays not asked yet for longer than a scan takes.
    func testTheTabOpensWithNoScanBeforeThePrimerWasSeen() {
        let app = launchOnConnections(primed: false)
        XCTAssertTrue(ShellUI.element("Let Dish find your PC", in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(app.buttons["Continue"].firstMatch.exists)
        XCTAssertTrue(app.buttons[Self.customConnection].firstMatch.exists)
        XCTAssertFalse(app.buttons[Self.scanAgain].firstMatch.isEnabled, "Scan again stays disabled until Local Network is primed")
        let notAsked = localNetworkOnDiagnostics(Self.localNetworkNotAsked, in: app)
        XCTAssertTrue(notAsked.waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(ShellUI.stays(notAsked, for: ShellUI.longerThanAScan), "no scan ran as the tab opened")
    }

    func testTappingContinueOnConnectionsPrimerPrimesAndStartsDiscovery() {
        let app = launchOnConnections(primed: false)
        let continueButton = app.buttons["Continue"].firstMatch
        XCTAssertTrue(continueButton.waitForExistence(timeout: ShellUI.patience))
        continueButton.tap()
        XCTAssertTrue(scannedPage(of: app).exists)
        XCTAssertTrue(app.buttons[Self.scanAgain].firstMatch.isEnabled)
        let allowed = localNetworkOnDiagnostics(Self.localNetworkAllowed, in: app)
        XCTAssertTrue(allowed.waitForExistence(timeout: ShellUI.patience), "Continue primed Local Network")
    }

    /// With the primer seen (its flag is dish-mac's `local_network_primed`)
    /// the tab looks for PCs as it opens: none answers, and the browse
    /// leaves the Local Network allowed.
    func testTheTabScansAsItOpensOnceThePrimerWasSeen() {
        let app = launchOnConnections(primed: true)
        XCTAssertTrue(scannedPage(of: app).exists, "the opening scan drew Connections")
        let allowed = localNetworkOnDiagnostics(Self.localNetworkAllowed, in: app)
        XCTAssertTrue(allowed.waitForExistence(timeout: ShellUI.patience), "the opening scan ran")
    }

    func testThePlusOnConnectionsOpensAddAPCByAddressAndCancelLowersIt() {
        let app = launchOnConnections(primed: true)
        XCTAssertTrue(scannedPage(of: app).exists, "the page is drawn before its toolbar is tapped")
        let add = app.buttons[Self.customConnection].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: ShellUI.patience))
        add.tap()
        let field = app.textFields[Self.addressExample].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(app.buttons["Connect"].firstMatch.waitForExistence(timeout: ShellUI.patience))
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: ShellUI.patience))
        cancel.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: ShellUI.patience), "Cancel lowered the sheet")
        XCTAssertTrue(ShellUI.tab("Connections", in: app).isSelected)
    }

    /// A long-press context menu on a paired PC's card reveals Forget (D-49)
    /// on the Connections list itself, which asks before the PC goes.
    func testAContextMenuOnAPairedCardRevealsForgetThisPC() {
        let app = launchOnConnections(["-wifi_list", ShellUI.plistData(ShellUI.remembered)])
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(ShellUI.rememberedName),")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: ShellUI.patience), "the remembered PC is listed as paired")
        // Hold past slow CI VM frame scheduling so UIContextMenuInteraction commits before touch-up.
        card.press(forDuration: 1.5)
        let forget = app.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(app.navigationBars["Connections"].exists, "the context menu revealed the action on the card, not the PC's page")
        forget.tap()
        XCTAssertTrue(app.staticTexts["Forget This PC"].firstMatch.waitForExistence(timeout: ShellUI.patience), "Forget asks first")
    }

    /// The empty page scrolls, so a pull reaches the refresh: the page comes
    /// back as it was, and the person's own scan leaves the Local Network
    /// allowed.
    func testPullingTheEmptyPageLooksForPCsAgain() throws {
        try XCTSkipIf(
            UIDevice.current.userInterfaceIdiom == .pad,
            "an iPad's list column does not take a pull to refresh on iPadOS 26; its Scan button is tested instead"
        )
        let app = launchOnConnections(primed: true)
        let target = scannedPage(of: app)
        // From the scrolled content itself: on an iPad the list is a column beside
        // the PC's page, and the window's middle is that page.
        let start = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 360)))
        XCTAssertTrue(target.waitForExistence(timeout: ShellUI.patience), "the page came back as it was")
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(ShellUI.tab("Connections", in: app).isSelected)
        let allowed = localNetworkOnDiagnostics(Self.localNetworkAllowed, in: app)
        XCTAssertTrue(allowed.waitForExistence(timeout: ShellUI.patience), "the pull ran a scan")
    }

    /// On an iPad the list is a column beside the PC's page, which iPadOS 26
    /// does not let a pull refresh; Scan in the column's toolbar looks for
    /// PCs again, which leaves the Local Network allowed.
    func testOnAnIPadScanBesideTheListLooksForPCsAgain() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the phone's list takes a pull instead")
        let app = launchOnConnections(primed: true)
        let target = scannedPage(of: app)
        let scan = app.buttons[Self.scanAgain].firstMatch
        XCTAssertTrue(scan.waitForExistence(timeout: ShellUI.patience))
        scan.tap()
        XCTAssertTrue(target.waitForExistence(timeout: ShellUI.patience), "the page came back as it was")
        let allowed = localNetworkOnDiagnostics(Self.localNetworkAllowed, in: app)
        XCTAssertTrue(allowed.waitForExistence(timeout: ShellUI.patience), "Scan ran a scan")
    }

    /// Empty D-88 Home shows pure Bindings only (no PCs primer or Manage connections),
    /// while Connections keeps its Local Network primer, Custom connection, and single Get Satellite link.
    func testHomeShowsPureBindingsEmptyStateAndConnectionsKeepsEmptyReachability() {
        let app = ShellUI.launch(welcomeCompleted: true, localNetworkPrimed: false)
        XCTAssertTrue(ShellUI.element("No active bindings", in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(app.buttons["Add a binding"].firstMatch.exists)
        XCTAssertFalse(ShellUI.element("Let Dish find your PC", in: app).exists, "D-88 Home shows pure Bindings only")
        XCTAssertFalse(app.buttons["Manage connections"].firstMatch.exists, "empty Home hides Manage connections")

        let connectionsTab = ShellUI.tab("Connections", in: app)
        XCTAssertTrue(connectionsTab.waitForExistence(timeout: ShellUI.patience))
        connectionsTab.tap()
        XCTAssertTrue(ShellUI.element("Let Dish find your PC", in: app).waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(app.buttons["Continue"].firstMatch.exists)
        XCTAssertFalse(ShellUI.element("Moonlight hosts", in: app).exists, "redundant Moonlight hosts doorway removed")
        XCTAssertTrue(app.buttons[Self.customConnection].firstMatch.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "Get Satellite").count, 1)

        let custom = app.buttons[Self.customConnection].firstMatch
        custom.tap()
        XCTAssertTrue(app.buttons["Satellite"].firstMatch.waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(app.buttons["Moonlight host"].firstMatch.exists)
        app.buttons["Cancel"].firstMatch.tap()

        app.buttons["Continue"].firstMatch.tap()
        XCTAssertTrue(scannedPage(of: app).exists)
        XCTAssertEqual(app.buttons.matching(identifier: "Get Satellite").count, 1)
        XCTAssertTrue(app.buttons[Self.scanAgain].firstMatch.exists)
    }

    /// Remembered PC detail offers D-88 Edit address prefilled with the PC's host.
    func testRememberedPCDetailOffersEditAddress() {
        let app = launchOnConnections(["-wifi_list", ShellUI.plistData(ShellUI.remembered)])
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(ShellUI.rememberedName),")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: ShellUI.patience))
        card.tap()

        let editAddress = ShellUI.scrolled(to: app.buttons["Edit address"].firstMatch, in: app)
        XCTAssertTrue(editAddress.waitForExistence(timeout: ShellUI.patience))
        editAddress.tap()

        XCTAssertTrue(app.buttons["Save address"].firstMatch.waitForExistence(timeout: ShellUI.patience))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Save address"].firstMatch.waitForNonExistence(timeout: ShellUI.patience))
    }
}
