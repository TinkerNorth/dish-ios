// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// Live Apple TV 4K (`tvOS`) UI tests driving `DishTVApp` via `XCUIRemote.shared`
/// against a real loopback Satellite (`LoopbackSatellite`) streaming real
/// ChaCha20-Poly1305 H.264 frames decoded via VideoToolbox:
/// - 4-tab Focus navigation (`Home`, `Controllers`, `Connections`, `Settings`)
/// - Zero-browser `TVLinkQRModal` in Settings › About
/// - Pairing continuity (`TVPairSheet` Path B code + Path A 4-drum `TVPinPicker`)
/// - Launching Play from Home Play Lane -> zero-chrome Play at rest ->
///   Menu button (`XCUIRemote.shared.press(.menu)`) summons Command Overlay
///   WITHOUT exiting to Apple TV Home (`app.state == .runningForeground`)
/// - Toggling Telemetry HUD, Game <-> Desktop Mode, 380 pt Quick Settings drawer,
///   `Leave stream` vs `Close app` -> `Force close` escalation.
@MainActor
final class DishTVUITests: XCTestCase {

    private static let patience: TimeInterval = 30
    private static let emptyList = plistData("[]")
    private static let interactiveOverlayTimeout = "20.0"

    private var satellite: LoopbackSatellite?

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        satellite?.stop()
        satellite = nil
    }

    func testFourTabNavigationAndAboutQrLinkModal() {
        let app = launchApp(
            extraArguments: [
                "-wifi_list", Self.emptyList,
                "-wifi_binding_list", Self.emptyList,
                "-moonlight_binding_list", Self.emptyList,
                "-moonlight_host_list", Self.emptyList
            ]
        )

        XCTAssertTrue(app.buttons["tv.home.addConnection"].waitForExistence(timeout: Self.patience))

        // Navigate across all 4 canonical tabs using XCUIRemote focus steering.
        selectTopTab("Controllers", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["tv.controllers"].waitForExistence(timeout: Self.patience))
        let emptyControllers = app.staticTexts["No controllers paired to this Apple TV"]
        let anyControllerRow = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "tv.controllers.row.")
        ).firstMatch
        XCTAssertTrue(emptyControllers.exists || anyControllerRow.exists, "Expected either empty state or attached controller row")

        selectTopTab("Connections", in: app)
        XCTAssertTrue(app.buttons["tv.connections.addPc"].waitForExistence(timeout: Self.patience))

        selectTopTab("Settings", in: app)
        let aboutRow = app.buttons["tv.settings.about"].firstMatch
        XCTAssertTrue(aboutRow.waitForExistence(timeout: Self.patience))
        focusAndSelect(aboutRow, in: app)

        let websiteRow = app.buttons["tv.about.website"].firstMatch
        XCTAssertTrue(websiteRow.waitForExistence(timeout: Self.patience))
        focusAndSelect(websiteRow, in: app)

        XCTAssertTrue(app.otherElements["tv.qrModal"].waitForExistence(timeout: Self.patience))
        XCTAssertTrue(app.staticTexts["tv.qrModal.url"].label.contains("dish.tinkernorth.com"))
        let doneBtn = app.buttons["tv.qrModal.done"].firstMatch
        XCTAssertTrue(doneBtn.waitForExistence(timeout: Self.patience))
        focusAndSelect(doneBtn, in: app)
        XCTAssertTrue(app.otherElements["tv.qrModal"].waitForNonExistence(timeout: Self.patience))
    }

    func testPairingSheetPathBCodeAndPathAPinPickerContinuity() throws {
        let sat = LoopbackSatellite()
        try sat.start()
        satellite = sat

        let app = launchApp(
            environment: ["DISH_UI_TEST_SATELLITES": sat.discoveredServerJSON()]
        )

        selectTopTab("Connections", in: app)
        let foundRow = app.buttons["tv.connections.found.\(sat.serverId)"].firstMatch
        XCTAssertTrue(foundRow.waitForExistence(timeout: Self.patience))
        focusAndSelect(foundRow, in: app)

        // Root TVPairSheet opens with Path B giant code + Path A 4-drum TVPinPicker side-by-side.
        let clientPin = app.staticTexts["pair.clientPin"].firstMatch
        XCTAssertTrue(clientPin.waitForExistence(timeout: Self.patience))
        let initialCode = clientPin.label
        XCTAssertEqual(initialCode.count, 4, "Path B must display a 4-digit approval code, got '\(initialCode)'")
        XCTAssertTrue(app.otherElements["tv.pair.pinPicker"].waitForExistence(timeout: Self.patience))

        // Submit wrong PIN (0000) via Path A -> error appears while Path B code stays intact!
        let submitBtn = app.buttons["tv.pair.submitPin"].firstMatch
        XCTAssertTrue(submitBtn.waitForExistence(timeout: Self.patience))
        focusAndSelect(submitBtn, in: app)

        XCTAssertTrue(app.staticTexts["tv.pair.pathAError"].waitForExistence(timeout: Self.patience))
        XCTAssertEqual(clientPin.label, initialCode, "Path A wrong PIN must never disturb Path B code")
        XCTAssertTrue(app.staticTexts["tv.pair.pathBStatus"].exists, "Path B countdown must remain active")

        // Approve Path B on PC -> pairing completes cleanly and sheet dismisses!
        sat.approveClientPin()
        XCTAssertTrue(app.otherElements["tv.pairSheet"].waitForNonExistence(timeout: Self.patience))
        XCTAssertTrue(app.buttons["tv.connections.paired.\(sat.serverId)"].waitForExistence(timeout: Self.patience))
    }

    func testPlayZeroChromeMenuSummonTelemetryDesktopModeQuickSettingsAndLeaveStream() throws {
        let sat = LoopbackSatellite(prePairedKeyHex: String(repeating: "ab", count: 32))
        try sat.start()
        satellite = sat

        let app = launchPairedHome(sat: sat, overlayHideSeconds: Self.interactiveOverlayTimeout)
        openPlayTile(pcId: sat.serverId, appId: "steamBigPicture", in: app)

        // Zero chrome at rest.
        XCTAssertFalse(app.buttons["play.overlay.leaveStream"].exists, "Overlay must start hidden at rest")
        XCTAssertFalse(app.otherElements["play.telemetryHud"].exists, "Telemetry HUD must start off")

        // Press Siri Remote Menu: MUST summon Command Overlay focused on Leave stream
        // and MUST NEVER drop to Apple TV Home Screen!
        XCUIRemote.shared.press(.menu)
        XCTAssertEqual(app.state, .runningForeground, "Menu during stream must never exit to Apple TV Home")
        let leaveBtn = app.buttons["play.overlay.leaveStream"].firstMatch
        XCTAssertTrue(leaveBtn.waitForExistence(timeout: Self.patience), "Menu must summon Command Overlay")
        XCTAssertTrue(app.buttons["play.overlay.resume"].exists)
        XCTAssertTrue(app.buttons["play.overlay.closeApp"].exists)
        XCTAssertTrue(app.buttons["play.overlay.inputMode"].exists)
        XCTAssertTrue(app.buttons["play.overlay.telemetry"].exists)
        XCTAssertTrue(app.buttons["play.overlay.quality"].exists)

        // Press Menu a second time -> dismisses cleanly back to live unobstructed video!
        XCUIRemote.shared.press(.menu)
        XCTAssertEqual(app.state, .runningForeground, "Second Menu press must stay in live video")
        XCTAssertTrue(leaveBtn.waitForNonExistence(timeout: Self.patience))
        XCTAssertTrue(app.otherElements["play.pictureSurface"].exists)

        // Summon again -> toggle Telemetry HUD (Off -> Compact) and Game -> Desktop Mode!
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(leaveBtn.waitForExistence(timeout: Self.patience))

        let telemetryBtn = app.buttons["play.overlay.telemetry"].firstMatch
        focusAndSelect(telemetryBtn, in: app)

        let modeBtn = app.buttons["play.overlay.inputMode"].firstMatch
        focusAndSelect(modeBtn, in: app)
        XCTAssertTrue(modeBtn.label.contains("Desktop"), "Mode button must flip to Desktop mode, got '\(modeBtn.label)'")

        // Open 380 pt Quick Settings drawer and dismiss cleanly!
        let qualityBtn = app.buttons["play.overlay.quality"].firstMatch
        focusAndSelect(qualityBtn, in: app)
        XCTAssertTrue(app.otherElements["play.quickSettingsDrawer"].waitForExistence(timeout: Self.patience))
        let drawerDone = app.buttons["tv.quickSettings.done"].firstMatch
        XCTAssertTrue(drawerDone.waitForExistence(timeout: Self.patience))
        focusAndSelect(drawerDone, in: app)
        XCTAssertTrue(app.otherElements["play.quickSettingsDrawer"].waitForNonExistence(timeout: Self.patience))

        // Dismiss overlay -> verify Telemetry HUD remains visible at rest!
        XCUIRemote.shared.press(.menu)
        let hud = app.descendants(matching: .any)["play.telemetryHud"].firstMatch
        XCTAssertTrue(hud.waitForExistence(timeout: Self.patience), "Telemetry HUD must stay visible once enabled")

        // Summon overlay and Leave stream -> keeps app running on PC!
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(leaveBtn.waitForExistence(timeout: Self.patience))
        focusAndSelect(leaveBtn, in: app)
        XCTAssertTrue(app.otherElements["play.pictureSurface"].waitForNonExistence(timeout: Self.patience))
        XCTAssertTrue(sat.screenDeletes.isEmpty, "Leave stream must keep app running on PC")
        XCTAssertTrue(sat.isAppRunning)
        XCTAssertEqual(sat.screenPosts.last?["video"] as? String, "none")
    }

    func testCloseAppEscalatesToForceClose() throws {
        let sat = LoopbackSatellite(prePairedKeyHex: String(repeating: "ab", count: 32))
        sat.keepStillRunningOnGracefulClose = true
        try sat.start()
        satellite = sat

        let app = launchPairedHome(
            sat: sat,
            closeWatchSeconds: "1.5",
            overlayHideSeconds: Self.interactiveOverlayTimeout
        )
        openPlayTile(pcId: sat.serverId, appId: "steamBigPicture", in: app)

        XCUIRemote.shared.press(.menu)
        let closeBtn = app.buttons["play.overlay.closeApp"].firstMatch
        XCTAssertTrue(closeBtn.waitForExistence(timeout: Self.patience))
        focusAndSelect(closeBtn, in: app)

        let confirmClose = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", "Close app", "play.overlay.closeApp")
        ).firstMatch
        XCTAssertTrue(confirmClose.waitForExistence(timeout: Self.patience))
        focusAndSelect(confirmClose, in: app)

        let forceBannerBtn = app.buttons["play.banner.forceClose"].firstMatch
        XCTAssertTrue(forceBannerBtn.waitForExistence(timeout: Self.patience))
        XCTAssertEqual(sat.screenDeletes, ["steamBigPicture"])
        XCTAssertTrue(sat.screenForceDeletes.isEmpty)

        focusAndSelect(forceBannerBtn, in: app)
        let confirmForce = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", "Force close", "play.banner.forceClose")
        ).firstMatch
        XCTAssertTrue(confirmForce.waitForExistence(timeout: Self.patience))
        focusAndSelect(confirmForce, in: app)

        XCTAssertTrue(app.otherElements["play.pictureSurface"].waitForNonExistence(timeout: Self.patience))
        XCTAssertEqual(sat.screenForceDeletes, ["steamBigPicture"])
        XCTAssertFalse(sat.isAppRunning)
    }

    // MARK: - Helpers

    private func launchPairedHome(
        sat: LoopbackSatellite,
        closeWatchSeconds: String? = nil,
        overlayHideSeconds: String? = nil
    ) -> XCUIApplication {
        let extra = [
            "-play_telemetry_hud_enabled", "NO"
        ]
        var env = [
            "DISH_UI_TEST_SATELLITES": sat.discoveredServerJSON(),
            "DISH_UI_TEST_REMEMBERED_WIFI": sat.rememberedListJSON(),
            "DISH_UI_TEST_PAIRING_KEYS": sat.pairingKeysJSON()
        ]
        if let closeWatchSeconds {
            env["DISH_UI_TEST_CLOSE_WATCH_SECONDS"] = closeWatchSeconds
        }
        if let overlayHideSeconds {
            env["DISH_UI_TEST_OVERLAY_HIDE_SECONDS"] = overlayHideSeconds
        }
        return launchApp(extraArguments: extra, environment: env)
    }

    private func launchApp(
        extraArguments: [String] = [],
        environment: [String: String] = [:]
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-local_network_primed", "YES"] + extraArguments
        for (key, value) in environment {
            app.launchEnvironment[key] = value
        }
        app.launch()
        return app
    }

    private func openPlayTile(pcId: String, appId: String, in app: XCUIApplication) {
        let tile = app.buttons["tv.playTile.\(pcId).\(appId)"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: Self.patience), "Expected Play tile \(appId)")
        focusAndSelect(tile, in: app)
        XCTAssertTrue(app.otherElements["play.pictureSurface"].waitForExistence(timeout: Self.patience))
        XCTAssertTrue(
            app.otherElements["play.statusBanner"].waitForNonExistence(timeout: Self.patience),
            "Starting banner must vanish once H.264 frames decode"
        )
    }

    private func selectTopTab(_ title: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[title].firstMatch
        if !tab.exists {
            XCUIRemote.shared.press(.up)
        }
        XCTAssertTrue(tab.waitForExistence(timeout: Self.patience), "Expected top tab \(title)")
        focusAndSelect(tab, in: app)
    }

    private func focusAndSelect(_ target: XCUIElement, in app: XCUIApplication) {
        var lastFrame: CGRect?
        var stuckCount = 0
        for _ in 0 ..< 32 {
            if target.hasFocus {
                XCUIRemote.shared.press(.select)
                return
            }
            let currentFrame = focusedFrame(in: app)
            let stuck = currentFrame != nil && currentFrame == lastFrame
            stuckCount = stuck ? stuckCount + 1 : 0
            lastFrame = currentFrame
            stepFocusToward(target, from: currentFrame, attempt: stuckCount)
        }
        XCTFail("Could not steer tvOS Focus Engine onto \(target.debugDescription)")
    }

    private func focusedFrame(in app: XCUIApplication) -> CGRect? {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists ? focused.frame : nil
    }

    private func stepFocusToward(_ target: XCUIElement, from current: CGRect?, attempt: Int) {
        guard let current else {
            XCUIRemote.shared.press(.down)
            return
        }
        let dest = target.frame
        let dx = dest.midX - current.midX
        let dy = dest.midY - current.midY
        let vDir: XCUIRemote.Button = dy >= 0 ? .down : .up
        let hDir: XCUIRemote.Button = dx >= 0 ? .right : .left
        let altV: XCUIRemote.Button = dy >= 0 ? .up : .down
        let altH: XCUIRemote.Button = dx >= 0 ? .left : .right
        let order: [XCUIRemote.Button] = abs(dy) > 24
            ? [vDir, hDir, altV, altH]
            : [hDir, vDir, altH, altV]
        XCUIRemote.shared.press(order[attempt % order.count])
    }

    private static func plistData(_ text: String) -> String {
        "<" + Data(text.utf8).map { String(format: "%02x", $0) }.joined() + ">"
    }
}
