// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// The Connections tab through the real app on the simulator: the "+" on its
/// toolbar opens the Add a PC by address sheet and Cancel lowers it, a long press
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

    /// A previous iPad play run can leave a binding that reconnects to Test PC.
    /// Override saved sessions in this test's argument domain only.
    private static let emptyList = ShellUI.plistData("[]")
    private static let noSavedSessions = [
        "-wifi_binding_list", emptyList, "-moonlight_binding_list", emptyList, "-moonlight_host_list", emptyList
    ]

    private static var longInventory: [String] {
        // Leave room for a full swipe even with two columns on a tall iPad.
        let rows = (1 ... 32).map { index in
            """
            {"id":"mid:pc-\(index)","name":"PC \(index)","ip":"192.0.2.\(index)",
            "udpPort":9876,"pairPort":9443,"httpPort":9443,"machineId":"pc-\(index)"}
            """
        }
        return [
            "-wifi_list", ShellUI.plistData("[\(rows.joined(separator: ","))]"),
            "-remembered_controllers_v1", emptyList
        ]
    }

    private static var longInventoryEnvironment: [String: String] {
        let entries = (1 ... 32).map { index in
            #""mid:pc-\#(index)":"\#(ShellUI.testPairingKey)""#
        }
        return [
            "DISH_UI_TEST_PAIRING_KEYS": "{\(entries.joined(separator: ","))}",
            "DISH_UI_TEST_SUPPRESS_AUTORECONNECT": "1"
        ]
    }

    func testHomeTitleAndAddShareTheToolbarBeforeAndAfterScrolling() {
        let app = ShellUI.launch(
            welcomeCompleted: true,
            extraArguments: Self.noSavedSessions + Self.longInventory,
            environment: Self.longInventoryEnvironment
        )
        let bar = app.navigationBars["Home"].firstMatch
        let add = bar.buttons["home.addBinding"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: ShellUI.patience))
        checkHomeTitleRow(bar, add: add)

        // The simulator can still supply connected hardware above the first PC.
        let controllers = app.staticTexts["home.availableControllers"].firstMatch
        let first = controllers.exists ? controllers : app.buttons["home.pc.mid:pc-1"].firstMatch
        XCTAssertTrue(first.isHittable)
        let inventory = app.scrollViews.containing(first.elementType, identifier: first.identifier).firstMatch
        inventory.swipeUp()
        XCTAssertFalse(first.exists && first.isHittable)
        checkHomeTitleRow(bar, add: add)
        add.tap()
        XCTAssertTrue(ShellUI.element("How do you want to play?", in: app).waitForExistence(timeout: ShellUI.patience))
    }

    /// iPadOS exposes the title on the navigation bar itself. On iPhone the
    /// separate title text catches a large title left below the toolbar.
    private func checkHomeTitleRow(_ bar: XCUIElement, add: XCUIElement) {
        let row = UIDevice.current.userInterfaceIdiom == .pad ? bar : bar.staticTexts["Home"].firstMatch
        guard row.exists else { return XCTFail("Missing Home title. \(bar.debugDescription)") }
        let button = add.frame
        XCTAssertTrue(button.minY ... button.maxY ~= row.frame.midY, bar.debugDescription)
        XCTAssertGreaterThan(button.midX, bar.frame.midX, bar.debugDescription)
        XCTAssertTrue(add.isHittable)
    }

    func testSearchingStaysAbovePairedPCsAsTheListScrolls() {
        let app = launchOnConnections(primed: true, Self.longInventory, environment: Self.longInventoryEnvironment)
        let first = app.buttons["connections.pc.mid:pc-1"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: ShellUI.patience))
        let search = app.staticTexts["Searching…"].firstMatch
        guard search.waitForExistence(timeout: ShellUI.patience) else {
            return XCTFail("Missing discovery progress above a long list. \(app.debugDescription)")
        }
        let column = first.frame
        let initialBottom = search.frame.maxY
        XCTAssertLessThanOrEqual(initialBottom, first.frame.minY)
        XCTAssertTrue(search.isHittable)
        first.swipeUp()
        XCTAssertFalse(first.exists && first.isHittable)
        // The large title can collapse. Its status remains between the toolbar
        // and the top of the inventory, in the list's column even on iPad.
        let scan = app.buttons[Self.scanAgain].firstMatch
        XCTAssertGreaterThanOrEqual(search.frame.minY, scan.frame.maxY)
        XCTAssertLessThanOrEqual(search.frame.maxY, initialBottom)
        XCTAssertTrue(column.minX ... column.maxX ~= search.frame.midX)
        XCTAssertTrue(app.frame.contains(search.frame))
        XCTAssertEqual(app.staticTexts.matching(identifier: "Searching…").count, 1)

        // Tap the visible coordinate without asking XCTest to scroll to a control.
        // A covered card must neither open its detail column nor start pairing.
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(scan.isHittable)
        XCTAssertFalse(app.buttons["Edit address"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Cancel"].firstMatch.exists)
    }

    /// The Connections tab, wherever the device draws its tabs, with the
    /// primer unseen unless a test says so.
    private func launchOnConnections(
        primed: Bool = false,
        _ extraArguments: [String] = [],
        environment: [String: String] = [:]
    ) -> XCUIApplication {
        let fixture = Self.noSavedSessions + extraArguments
        let app = ShellUI.launch(
            welcomeCompleted: true,
            localNetworkPrimed: primed,
            extraArguments: fixture,
            environment: environment
        )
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

    func testAContextMenuOnAPairedCardRevealsForgetThisPC() {
        let app = launchOnConnections(ShellUI.withARememberedPC, environment: ShellUI.withARememberedPCEnvironment)
        let identifier = "connections.pc.mid:wave-g3"
        if UIDevice.current.userInterfaceIdiom == .pad {
            selectPCInSplitView(identifier, in: app)
        }
        checkForgetMenu(on: identifier, in: "Connections", app: app)
    }

    /// Finish loading the detail column before the sidebar receives a long press.
    private func selectPCInSplitView(_ identifier: String, in app: XCUIApplication) {
        let card = app.buttons[identifier].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: ShellUI.patience))
        card.tap()
        XCTAssertTrue(app.buttons["Edit address"].firstMatch.waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(card.isHittable, "the selected PC remains in the sidebar")
    }

    func testHomeUsesTheSamePairedPCMenu() {
        let fixture = Self.noSavedSessions + ShellUI.withARememberedPC
        let app = ShellUI.launch(
            welcomeCompleted: true,
            extraArguments: fixture,
            environment: ShellUI.withARememberedPCEnvironment
        )
        checkForgetMenu(on: "home.pc.mid:wave-g3", in: "Home", app: app)
    }

    private func checkForgetMenu(on id: String, in place: String, app: XCUIApplication) {
        let page = app.navigationBars[place].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: ShellUI.patience))
        let card = app.buttons[id].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: ShellUI.patience))
        let target = ShellUI.scrolled(to: card, in: app)
        XCTAssertTrue(target.isHittable)
        XCTAssertTrue(target.label.hasPrefix(ShellUI.rememberedName))
        // Allow UIContextMenuInteraction to commit before lifting, even on a busy simulator.
        target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 4)
        let forget = app.buttons["Forget"].firstMatch
        guard forget.waitForExistence(timeout: ShellUI.patience) else {
            return XCTFail("No Forget command on \(id). \(app.debugDescription)")
        }
        forget.tap()
        XCTAssertTrue(app.staticTexts["Forget This PC"].firstMatch.waitForExistence(timeout: ShellUI.patience), "Forget asks first")
        XCTAssertTrue(page.exists, "The command stays on \(place)")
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
        // Pull inside the list even when the empty page's status is pinned above it.
        let start = app.scrollViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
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

    func testKnownOfflineHardwareKeepsOneSetupActionInTheToolbar() {
        let saved = """
        [{"id":"test.pad","name":"Saved pad","link":"bluetooth","family":"xbox","hasMotion":false,
        "hasTouchpad":false,"hasRumble":true,"hasTriggerEffects":false,"hasLightbar":false,
        "hasPlayerLeds":false,"hasBattery":true,"trackpads":"none"}]
        """
        let fixture = Self.noSavedSessions + ["-wifi_list", Self.emptyList, "-remembered_controllers_v1", ShellUI.plistData(saved)]
        let app = ShellUI.launch(welcomeCompleted: true, extraArguments: fixture)
        let pad = ShellUI.scrolled(to: ShellUI.element(startingWith: "Saved pad", in: app), in: app)
        XCTAssertTrue(pad.waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(app.navigationBars.buttons["home.addBinding"].firstMatch.exists)
        XCTAssertFalse(ShellUI.element("No active bindings", in: app).exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Add a binding")).count, 1)
    }

    func testEmptyHomeOffersSetupAndConnectionsKeepsEmptyReachability() {
        let fixture = Self.noSavedSessions + ["-wifi_list", Self.emptyList, "-remembered_controllers_v1", Self.emptyList]
        let app = ShellUI.launch(welcomeCompleted: true, localNetworkPrimed: false, extraArguments: fixture)
        let add = app.buttons.matching(NSPredicate(format: "label == %@", "Add a binding"))
        XCTAssertTrue(add.firstMatch.waitForExistence(timeout: ShellUI.patience))
        XCTAssertEqual(add.count, 1)
        let hardware = app.staticTexts["home.availableControllers"].firstMatch
        let toolbar = app.navigationBars.buttons["home.addBinding"].firstMatch
        let emptyCard = ShellUI.element("No active bindings", in: app)
        if hardware.exists {
            XCTAssertTrue(toolbar.exists)
            XCTAssertFalse(emptyCard.exists)
            XCTAssertTrue(app.buttons["Bind"].firstMatch.exists)
        } else {
            XCTAssertTrue(emptyCard.exists)
            XCTAssertFalse(toolbar.exists)
        }
        XCTAssertFalse(ShellUI.element("Let Dish find your PC", in: app).exists, "The discovery primer belongs to Connections")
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
        let app = launchOnConnections(ShellUI.withARememberedPC, environment: ShellUI.withARememberedPCEnvironment)
        XCTAssertTrue(app.navigationBars["Connections"].firstMatch.waitForExistence(timeout: ShellUI.patience))
        let card = app.buttons["connections.pc.mid:wave-g3"].firstMatch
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
