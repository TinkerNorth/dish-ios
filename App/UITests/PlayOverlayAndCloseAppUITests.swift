// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// D-96 critical-flow UI tests against a real loopback Satellite streaming
/// real ChaCha20-Poly1305 H.264 frames decoded via VideoToolbox on iPhone and
/// iPad: zero-chrome-at-rest video surface, tap-to-summon overlay, 4 s
/// auto-dismiss, opt-in 2 Hz Telemetry HUD, Sound + Controls + summon handle,
/// Leave stream vs Close app + Force close (`?force=true`), and Desktop close
/// hidden.
@MainActor
final class PlayOverlayAndCloseAppUITests: XCTestCase {

    private static let emptyList = ShellUI.plistData("[]")
    /// Generous overlay timeout for tests that exercise multi-step overlay
    /// interactions rather than auto-dismiss timing, so slow CI AX snapshots
    /// never race with a 4 s timer.
    private static let interactiveOverlayTimeout = "15.0"

    private var satellite: LoopbackSatellite?

    override func tearDown() async throws {
        satellite?.stop()
        satellite = nil
    }

    func testZeroChromeAtRestAndFourSecondOverlayAutoDismiss() throws {
        let sat = LoopbackSatellite(prePairedKeyHex: String(repeating: "ab", count: 32))
        try sat.start()
        satellite = sat

        let app = launchPairedHome(sat: sat, overlayHideSeconds: "4.0")
        openAppTile("Steam Big Picture", in: app)

        XCTAssertFalse(app.buttons["play.overlay.resume"].exists, "Zero chrome at rest: overlay must start hidden")
        XCTAssertFalse(app.otherElements["play.telemetryHud"].exists, "Telemetry HUD must be off by default")
        XCTAssertFalse(app.buttons["play.summonHandle"].exists, "Summon handle stays hidden when no touch controls are active")

        summonOverlay(in: app)
        // Capture one atomic AX snapshot so slow CI simulators cannot race 6 sequential
        // IPC queries against the 4 s auto-dismiss timer.
        let snapshot = try app.snapshot()
        let overlayButtons = Self.buttonIdentifiers(in: snapshot)
        for identifier in [
            "play.overlay.resume",
            "play.overlay.leaveStream",
            "play.overlay.closeApp",
            "play.overlay.telemetry",
            "play.overlay.sound",
            "play.overlay.controls"
        ] {
            XCTAssertTrue(overlayButtons.contains(identifier), "Missing D-96 overlay button \(identifier)")
        }
        XCTAssertTrue(
            app.buttons["play.overlay.resume"].waitForNonExistence(timeout: 10),
            "Command overlay must auto-dismiss after 4 seconds of inactivity"
        )
    }

    func testTelemetryHudSoundControlsAndLeaveStream() throws {
        let sat = LoopbackSatellite(prePairedKeyHex: String(repeating: "ab", count: 32))
        try sat.start()
        satellite = sat

        let app = launchPairedHome(sat: sat, overlayHideSeconds: Self.interactiveOverlayTimeout)
        openAppTile("Steam Big Picture", in: app)

        summonOverlay(in: app)
        app.buttons["play.overlay.telemetry"].firstMatch.tap()
        app.buttons["play.overlay.sound"].firstMatch.tap()
        let audioLocalMute = app.switches["play.audio.localMute"].firstMatch
        XCTAssertTrue(audioLocalMute.waitForExistence(timeout: ShellUI.patience), "Audio stream sheet must open")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(
            app.buttons["play.overlay.resume"].waitForExistence(timeout: ShellUI.patience),
            "Closing Audio sheet must return to overlay"
        )
        app.buttons["play.overlay.resume"].firstMatch.tap()
        XCTAssertTrue(app.buttons["play.overlay.resume"].waitForNonExistence(timeout: ShellUI.patience))

        let hud = app.descendants(matching: .any)["play.telemetryHud"].firstMatch
        XCTAssertTrue(hud.waitForExistence(timeout: ShellUI.patience), "Telemetry HUD must stay visible at rest once toggled on")
        XCTAssertTrue(hud.label.contains("320"), "Telemetry HUD should display decoded stream resolution, got '\(hud.label)'")

        summonOverlay(in: app)
        app.buttons["play.overlay.controls"].firstMatch.tap()
        let gamepadOption = app.buttons["Gamepad"].firstMatch
        XCTAssertTrue(gamepadOption.waitForExistence(timeout: ShellUI.patience))
        gamepadOption.tap()

        let summonHandle = app.buttons["play.summonHandle"].firstMatch
        XCTAssertTrue(summonHandle.waitForExistence(timeout: ShellUI.patience))
        summonHandle.tap()
        XCTAssertTrue(app.buttons["play.overlay.leaveStream"].waitForExistence(timeout: ShellUI.patience))

        app.buttons["play.overlay.leaveStream"].firstMatch.tap()
        XCTAssertTrue(app.otherElements["play.pictureSurface"].waitForNonExistence(timeout: ShellUI.patience))
        XCTAssertTrue(sat.screenDeletes.isEmpty, "Leave stream must never DELETE the running app")
        XCTAssertTrue(sat.isAppRunning, "Leave stream must keep Steam Big Picture running on the PC")
        XCTAssertEqual(sat.screenPosts.last?["video"] as? String, "none")
    }

    func testCloseAppAndForceCloseEscalation() throws {
        let sat = LoopbackSatellite(prePairedKeyHex: String(repeating: "ab", count: 32))
        sat.keepStillRunningOnGracefulClose = true
        try sat.start()
        satellite = sat

        let app = launchPairedHome(
            sat: sat,
            closeWatchSeconds: "1.5",
            overlayHideSeconds: Self.interactiveOverlayTimeout
        )
        openAppTile("Steam Big Picture", in: app)

        summonOverlay(in: app)
        let closeBtn = app.buttons["play.overlay.closeApp"].firstMatch
        XCTAssertTrue(closeBtn.waitForExistence(timeout: ShellUI.patience))
        closeBtn.tap()

        XCTAssertTrue(ShellUI.element("Close Steam Big Picture?", in: app).waitForExistence(timeout: ShellUI.patience))
        tapDialogDestructiveButton("Close app", excludingIdentifier: "play.overlay.closeApp", in: app)

        let forceCloseBanner = app.buttons["play.banner.forceClose"].firstMatch
        XCTAssertTrue(forceCloseBanner.waitForExistence(timeout: ShellUI.patience))
        XCTAssertTrue(ShellUI.element("Steam Big Picture is still running.", in: app).exists)
        XCTAssertEqual(sat.screenDeletes, ["steamBigPicture"])
        XCTAssertTrue(sat.screenForceDeletes.isEmpty)

        forceCloseBanner.tap()
        XCTAssertTrue(ShellUI.element("Force close Steam Big Picture?", in: app).waitForExistence(timeout: ShellUI.patience))
        tapDialogDestructiveButton("Force close", excludingIdentifier: "play.banner.forceClose", in: app)

        XCTAssertTrue(app.otherElements["play.pictureSurface"].waitForNonExistence(timeout: ShellUI.patience))
        XCTAssertEqual(sat.screenForceDeletes, ["steamBigPicture"])
        XCTAssertFalse(sat.isAppRunning)
    }

    func testDesktopStreamHidesCloseAppAction() throws {
        let sat = LoopbackSatellite(prePairedKeyHex: String(repeating: "ab", count: 32))
        try sat.start()
        satellite = sat

        let app = launchPairedHome(sat: sat, overlayHideSeconds: Self.interactiveOverlayTimeout)
        openAppTile("Desktop", in: app)
        let summonHandle = app.buttons["play.summonHandle"].firstMatch
        XCTAssertTrue(summonHandle.waitForExistence(timeout: ShellUI.patience), "Desktop Mode must expose the summon handle")
        summonHandle.tap()
        XCTAssertTrue(app.buttons["play.overlay.resume"].waitForExistence(timeout: ShellUI.patience))
        let leave = app.buttons["play.overlay.leaveStream"].firstMatch
        XCTAssertTrue(leave.exists, "Desktop overlay must expose Leave stream")
        XCTAssertFalse(app.buttons["play.overlay.closeApp"].exists, "Desktop stream must never expose Close app")

        leave.tap()
        XCTAssertTrue(app.otherElements["play.pictureSurface"].waitForNonExistence(timeout: ShellUI.patience))
    }

    // MARK: - Helpers

    private func launchPairedHome(
        sat: LoopbackSatellite,
        closeWatchSeconds: String? = nil,
        overlayHideSeconds: String? = nil
    ) -> XCUIApplication {
        let extra = [
            "-wifi_list", ShellUI.plistData(sat.rememberedListJSON()),
            "-wifi_binding_list", Self.emptyList,
            "-moonlight_binding_list", Self.emptyList,
            "-moonlight_host_list", Self.emptyList,
            "-play_telemetry_hud_enabled", "NO"
        ]
        var env = [
            "DISH_UI_TEST_SATELLITES": sat.discoveredServerJSON(),
            "DISH_UI_TEST_PAIRING_KEYS": sat.pairingKeysJSON()
        ]
        if let closeWatchSeconds {
            env["DISH_UI_TEST_CLOSE_WATCH_SECONDS"] = closeWatchSeconds
        }
        if let overlayHideSeconds {
            env["DISH_UI_TEST_OVERLAY_HIDE_SECONDS"] = overlayHideSeconds
        }
        return ShellUI.launch(welcomeCompleted: true, localNetworkPrimed: true, extraArguments: extra, environment: env)
    }

    private func openAppTile(_ appName: String, in app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["home.playSection"].waitForExistence(timeout: ShellUI.patience))
        let tile = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Play \(appName)")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: ShellUI.patience), "Expected Play tile for \(appName)")
        tile.tap()
        let surface = app.otherElements["play.pictureSurface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: ShellUI.patience), "Full-bleed video surface must open")
        XCTAssertTrue(
            app.otherElements["play.statusBanner"].waitForNonExistence(timeout: ShellUI.patience),
            "Starting banner must vanish once real H.264 frames decode"
        )
    }

    private func summonOverlay(in app: XCUIApplication) {
        let surface = app.otherElements["play.pictureSurface"].firstMatch
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["play.overlay.resume"].waitForExistence(timeout: ShellUI.patience))
    }

    private func tapDialogDestructiveButton(_ title: String, excludingIdentifier: String, in app: XCUIApplication) {
        let candidates = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", title, excludingIdentifier))
        let target = candidates.firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: ShellUI.patience), "Dialog button '\(title)' not found")
        target.tap()
    }

    private static func buttonIdentifiers(in root: any XCUIElementSnapshot) -> Set<String> {
        var result = Set<String>()
        var stack: [any XCUIElementSnapshot] = [root]
        while let node = stack.popLast() {
            if node.elementType == .button, !node.identifier.isEmpty {
                result.insert(node.identifier)
            }
            stack.append(contentsOf: node.children)
        }
        return result
    }
}
