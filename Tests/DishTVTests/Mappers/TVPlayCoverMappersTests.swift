// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import SwiftUI
import XCTest

/// What the Apple TV Play surface draws and asks, from the two narrow Play
/// slices: its chrome, its status banner, the confirmations its commands
/// open, and the command overlay. Its drawers are in `TVPlayDrawerMappersTests`.
final class TVPlayCoverMappersTests: XCTestCase {

    private let words = L10n.app
    private let hades = ActivePictureFacts(pcId: "pc-1", pcName: "Den PC", appId: "hades", appName: "Hades")

    private func stack(_ events: PlayOverlayEvent...) -> PlayOverlayStack {
        var stack = PlayOverlayStack()
        for event in events {
            _ = reducePlayOverlay(&stack, event)
        }
        return stack
    }

    // MARK: - Chrome

    func testAQuietStreamKeepsTheFocusSentinelAndNoChrome() {
        let chrome = tvPlayCoverChromeState(picture: hades, overlay: PlayOverlayFacts(), words: words)
        XCTAssertEqual(chrome.pcId, "pc-1")
        XCTAssertFalse(chrome.overlayVisible)
        XCTAssertNil(chrome.activeSubmenu)
        XCTAssertNil(chrome.activeConfirm)
        XCTAssertNil(chrome.banner)
        XCTAssertFalse(chrome.interactiveChrome)
        XCTAssertTrue(chrome.showFocusSentinel)
        XCTAssertFalse(chrome.showSwitchAppStrip)
        XCTAssertFalse(chrome.isBlockingSubmenuOpen)
        XCTAssertEqual(chrome.chromeKey, TVChromeOwnershipKey(overlayVisible: false, interactiveChrome: false, bannerActionable: false))
        XCTAssertEqual(chrome.confirmMessage, "")
        XCTAssertEqual(tvPlayCoverChromeState(picture: ActivePictureFacts(), overlay: PlayOverlayFacts(), words: words).pcId, "")
    }

    func testTheTelemetryOverlayShowsForThePCOfAStreamThatHasItOn() {
        func hudPcId(_ picture: ActivePictureFacts) -> String? {
            tvPlayCoverChromeState(picture: picture, overlay: PlayOverlayFacts(), words: words).telemetryHudPcId
        }
        XCTAssertEqual(hudPcId(ActivePictureFacts(pcId: "pc-1", telemetryHudEnabled: true)), "pc-1")
        XCTAssertNil(hudPcId(ActivePictureFacts(pcId: "pc-1", telemetryHudEnabled: false)), "the overlay is off")
        XCTAssertNil(hudPcId(ActivePictureFacts(telemetryHudEnabled: true)), "no stream to measure")
    }

    func testTheSwitchAppStripIsNotABlockingSubmenuAndEveryOtherSubmenuIs() {
        let strip = PlayOverlayFacts(isOverlayVisible: true, stack: stack(.openSubmenu(.switchApp, from: .switchApp)))
        let withStrip = tvPlayCoverChromeState(picture: hades, overlay: strip, words: words)
        XCTAssertTrue(withStrip.showSwitchAppStrip)
        XCTAssertFalse(withStrip.isBlockingSubmenuOpen)
        XCTAssertTrue(withStrip.interactiveChrome)
        XCTAssertFalse(withStrip.showFocusSentinel)

        let drawer = PlayOverlayFacts(isOverlayVisible: true, stack: stack(.openSubmenu(.audioStream, from: .sound)))
        let withDrawer = tvPlayCoverChromeState(picture: hades, overlay: drawer, words: words)
        XCTAssertFalse(withDrawer.showSwitchAppStrip)
        XCTAssertTrue(withDrawer.isBlockingSubmenuOpen)
        XCTAssertEqual(withDrawer.activeSubmenu, .audioStream)
    }

    func testAConfirmationOrAnActionableBannerIsInteractiveChromeWithTheOverlayHidden() {
        let confirming = PlayOverlayFacts(stack: stack(.openConfirmation(.closeApp(appId: "hades", appName: "Hades"))))
        let withConfirm = tvPlayCoverChromeState(picture: hades, overlay: confirming, words: words)
        XCTAssertEqual(withConfirm.activeConfirm, .closeApp(appId: "hades", appName: "Hades"))
        XCTAssertTrue(withConfirm.interactiveChrome)
        XCTAssertFalse(withConfirm.showFocusSentinel)
        XCTAssertEqual(withConfirm.confirmTitle, words.closeAppConfirmTitle("Hades"))

        let stillRunning = PlayOverlayFacts(status: .stillRunning, stillRunningAppId: "hades")
        let withBanner = tvPlayCoverChromeState(picture: hades, overlay: stillRunning, words: words)
        XCTAssertTrue(withBanner.interactiveChrome)
        XCTAssertTrue(withBanner.chromeKey.shouldFocusBanner)
        XCTAssertTrue(withBanner.chromeKey.chromeOpen)

        let starting = tvPlayCoverChromeState(picture: hades, overlay: PlayOverlayFacts(status: .starting), words: words)
        XCTAssertNotNil(starting.banner)
        XCTAssertFalse(starting.interactiveChrome, "a banner with nothing to press leaves focus with the stream")
        XCTAssertTrue(starting.showFocusSentinel)
    }

    func testTheOwnershipKeyFocusesTheBannerOnlyOnceTheOverlayIsGone() {
        XCTAssertFalse(TVChromeOwnershipKey(overlayVisible: true, interactiveChrome: true, bannerActionable: true).shouldFocusBanner)
        XCTAssertTrue(TVChromeOwnershipKey(overlayVisible: false, interactiveChrome: true, bannerActionable: true).shouldFocusBanner)
        XCTAssertFalse(TVChromeOwnershipKey(overlayVisible: false, interactiveChrome: false, bannerActionable: false).chromeOpen)
        XCTAssertTrue(TVChromeOwnershipKey(overlayVisible: true, interactiveChrome: false, bannerActionable: false).chromeOpen)
    }

    func testSavingForTheGameNeedsAGameAndTheFrameRateFallsBackToTheDisplays() {
        XCTAssertTrue(tvPlayCoverChromeState(picture: hades, overlay: PlayOverlayFacts(), words: words).canSaveForGame)
        let desktop = ActivePictureFacts(pcId: "pc-1", appId: "desktop", appIsDesktop: true)
        XCTAssertFalse(tvPlayCoverChromeState(picture: desktop, overlay: PlayOverlayFacts(), words: words).canSaveForGame)
        let noApp = ActivePictureFacts(pcId: "pc-1")
        XCTAssertFalse(tvPlayCoverChromeState(picture: noApp, overlay: PlayOverlayFacts(), words: words).canSaveForGame)

        var pinned = hades
        pinned.displayMaxFps = 120
        XCTAssertEqual(tvPlayCoverChromeState(picture: pinned, overlay: PlayOverlayFacts(), words: words).streamFps, 120)
        pinned.quickSettings.frameRate = .fps90
        XCTAssertEqual(tvPlayCoverChromeState(picture: pinned, overlay: PlayOverlayFacts(), words: words).streamFps, 90)
    }

    // MARK: - Status banner

    func testEveryStatusHasItsOwnBannerWordsAndColour() {
        let expected: [(PicturePillStatus, String, Color)] = [
            (.starting, words.screenStarting, DishTheme.onSurface),
            (.applying, words.applyingStatus, DishTheme.onSurface),
            (.switching, words.switchingStatus, DishTheme.onSurface),
            (.stoppedResponding, words.stoppedResponding, DishTheme.warning),
            (.screenNotAvailable, words.screenNotAvailable, DishTheme.warning),
            (.closing, words.appClosing, DishTheme.onSurface),
            (.couldntPlaySound, words.couldntPlayTheSound, DishTheme.muted),
            (.soundOff, words.soundOff, DishTheme.muted)
        ]
        for (status, text, color) in expected {
            let banner = tvPlayStatusBanner(picture: hades, overlay: PlayOverlayFacts(status: status), words: words)
            XCTAssertEqual(banner?.text, text, "\(status)")
            XCTAssertEqual(banner?.textColor, color, "\(status)")
            XCTAssertEqual(banner?.isActionable, false, "\(status)")
        }
    }

    func testAStillRunningAppOffersForceCloseUnlessItIsTheDesktop() {
        let named = PlayOverlayFacts(status: .stillRunning, stillRunningAppId: "celeste", stillRunningAppName: "Celeste")
        let banner = tvPlayStatusBanner(picture: hades, overlay: named, words: words)
        XCTAssertEqual(banner?.text, words.appIsStillRunning("Celeste"))
        XCTAssertEqual(banner?.textColor, DishTheme.warning)
        XCTAssertEqual(banner?.showForceClose, true)
        XCTAssertEqual(banner?.dismissible, true)
        XCTAssertNil(banner?.diagnosticFix)

        let desktop = ActivePictureFacts(pcId: "pc-1", appId: "desktop", appIsDesktop: true)
        let onDesktop = tvPlayStatusBanner(picture: desktop, overlay: PlayOverlayFacts(status: .stillRunning), words: words)
        XCTAssertEqual(onDesktop?.text, words.appIsStillRunning(words.appStillRunning))
        XCTAssertEqual(onDesktop?.showForceClose, false)
        XCTAssertEqual(onDesktop?.isActionable, true, "it can still be dismissed")
    }

    func testADiagnosticFixIsOfferedOnlyWhenNoStatusIsUp() {
        let fix = StreamDiagnosticFix.udpPortBlocked(port: 47998)
        let offered = tvPlayStatusBanner(picture: hades, overlay: PlayOverlayFacts(diagnosticFix: fix), words: words)
        XCTAssertEqual(offered?.text, tvDiagnosticFixCopy(fix, words: words).message)
        XCTAssertEqual(offered?.textColor, DishTheme.warning)
        XCTAssertEqual(offered?.diagnosticFix, fix)
        XCTAssertEqual(offered?.isActionable, true)
        XCTAssertEqual(offered?.showForceClose, false)
        XCTAssertEqual(offered?.dismissible, false)

        let busy = tvPlayStatusBanner(picture: hades, overlay: PlayOverlayFacts(status: .applying, diagnosticFix: fix), words: words)
        XCTAssertEqual(busy?.text, words.applyingStatus, "a status takes the banner first")
        XCTAssertNil(busy?.diagnosticFix)
        XCTAssertNil(tvPlayStatusBanner(picture: hades, overlay: PlayOverlayFacts(), words: words))
    }

    // MARK: - Close app and Force close

    func testCloseAppNamesTheAppAsThePictureDoesAndByItsIdWhenThePictureHasNoName() {
        XCTAssertEqual(
            tvCloseAppConfirmation(appId: "hades", picture: hades),
            .closeApp(appId: "hades", appName: "Hades")
        )
        XCTAssertEqual(
            tvCloseAppConfirmation(appId: "hades", picture: ActivePictureFacts()),
            .closeApp(appId: "hades", appName: "hades")
        )
    }

    func testForceCloseNamesTheStillRunningAppFirstThenThePicturesThenTheId() {
        XCTAssertEqual(
            tvForceCloseAppConfirmation(appId: "celeste", picture: hades, overlay: PlayOverlayFacts(stillRunningAppName: "Celeste")),
            .forceCloseApp(appId: "celeste", appName: "Celeste")
        )
        XCTAssertEqual(
            tvForceCloseAppConfirmation(appId: "hades", picture: hades, overlay: PlayOverlayFacts()),
            .forceCloseApp(appId: "hades", appName: "Hades")
        )
        XCTAssertEqual(
            tvForceCloseAppConfirmation(appId: "hades", picture: ActivePictureFacts(), overlay: PlayOverlayFacts()),
            .forceCloseApp(appId: "hades", appName: "hades")
        )
    }

    func testTheAppToForceCloseIsTheStillRunningOneThenThePicturesAndNeverTheDesktop() {
        XCTAssertEqual(tvForceCloseAppId(picture: hades, overlay: PlayOverlayFacts(stillRunningAppId: "celeste")), "celeste")
        XCTAssertEqual(tvForceCloseAppId(picture: hades, overlay: PlayOverlayFacts()), "hades")
        XCTAssertNil(tvForceCloseAppId(picture: ActivePictureFacts(), overlay: PlayOverlayFacts()))
        let desktopSession = ActivePictureFacts(appId: "hades", appIsDesktop: true)
        XCTAssertNil(tvForceCloseAppId(picture: desktopSession, overlay: PlayOverlayFacts(stillRunningAppId: "hades")))
        let desktopApp = PlayOverlayFacts(stillRunningAppId: ScreenDecisions.desktopAppId)
        XCTAssertNil(tvForceCloseAppId(picture: hades, overlay: desktopApp))
    }

    func testTheForceCloseNameFallsBackFromTheStillRunningAppToThePicturesToAGeneralWord() {
        XCTAssertEqual(
            tvForceCloseAppName(picture: hades, overlay: PlayOverlayFacts(stillRunningAppName: "Celeste"), words: words),
            "Celeste"
        )
        XCTAssertEqual(tvForceCloseAppName(picture: hades, overlay: PlayOverlayFacts(), words: words), "Hades")
        XCTAssertEqual(tvForceCloseAppName(picture: ActivePictureFacts(), overlay: PlayOverlayFacts(), words: words), words.appStillRunning)
    }

    // MARK: - Confirmation dialog

    func testEveryConfirmationHasItsTitleAndNoneFallsBackToForceClose() {
        func title(_ confirm: PlayOverlayConfirmation?) -> String {
            tvConfirmDialogTitle(confirm, picture: hades, overlay: PlayOverlayFacts(), words: words)
        }
        XCTAssertEqual(title(.closeApp(appId: "a", appName: "Celeste")), words.closeAppConfirmTitle("Celeste"))
        XCTAssertEqual(title(.forceCloseApp(appId: "a", appName: "Celeste")), words.forceCloseConfirmTitle("Celeste"))
        XCTAssertEqual(title(.discardPendingChanges), words.discardPendingChangesTitle)
        XCTAssertEqual(title(nil), words.forceCloseConfirmTitle("Hades"))
    }

    func testEveryConfirmationHasItsMessageAndClosingForSeveralViewersSaysSo() {
        func message(_ confirm: PlayOverlayConfirmation?, viewers: Int = 0) -> String {
            let overlay = PlayOverlayFacts(multiStreamFacts: MultiStreamFacts(enabled: true, activeViewerCount: viewers))
            return tvConfirmDialogMessage(confirm, overlay: overlay, words: words)
        }
        let close = PlayOverlayConfirmation.closeApp(appId: "a", appName: "Celeste")
        XCTAssertEqual(message(close), paragraph(words.closeAppConfirmBody, words.closeAppStopsEverywhereNote))
        XCTAssertEqual(message(close, viewers: 1), paragraph(words.closeAppConfirmBody, words.closeAppStopsEverywhereNote))
        XCTAssertEqual(message(close, viewers: 2), words.closesAppForAllViewers("Celeste", 2), "two viewers are several")
        XCTAssertEqual(message(close, viewers: 3), words.closesAppForAllViewers("Celeste", 3))
        XCTAssertEqual(message(.forceCloseApp(appId: "a", appName: "Celeste")), words.unsavedProgressWillBeLost("Celeste"))
        XCTAssertEqual(message(.discardPendingChanges), words.discardPendingChangesMessage)
        XCTAssertEqual(message(nil), "")
    }

    // MARK: - Command overlay

    private func command(
        _ picture: ActivePictureFacts,
        _ overlay: PlayOverlayFacts = PlayOverlayFacts(),
        strip: Bool = false
    ) -> TVCommandOverlayState {
        tvCommandOverlayState(picture: picture, overlay: overlay, showSwitchAppStrip: strip, words: words)
    }

    func testTheTitleNamesTheAppAndThePCAndFallsBackStepByStep() {
        XCTAssertEqual(command(hades).overlayTitle, ["Hades", "Den PC"].joined(separator: lineSeparator))
        XCTAssertEqual(command(ActivePictureFacts(pcId: "pc-1", pcName: "Den PC")).overlayTitle, "Den PC")
        XCTAssertEqual(command(ActivePictureFacts(pcId: "pc-1", pcName: "Den PC", appName: "")).overlayTitle, "Den PC")
        XCTAssertEqual(command(ActivePictureFacts(pcId: "pc-1")).overlayTitle, "pc-1")
        XCTAssertEqual(command(ActivePictureFacts()).overlayTitle, words.pc)
    }

    func testOnlyAGameCanBeClosedAndTheButtonEscalatesOnceItIsStillRunning() {
        XCTAssertEqual(command(hades).closeableAppId, "hades")
        XCTAssertFalse(command(hades).isForceCloseEscalated)
        XCTAssertTrue(command(hades, PlayOverlayFacts(stillRunningAppId: "hades")).isForceCloseEscalated)
        XCTAssertFalse(command(hades, PlayOverlayFacts(stillRunningAppId: "celeste")).isForceCloseEscalated)

        XCTAssertNil(command(ActivePictureFacts(pcId: "pc-1")).closeableAppId)
        XCTAssertNil(command(ActivePictureFacts(pcId: "pc-1", appId: "hades", appIsDesktop: true)).closeableAppId)
        let desktop = ActivePictureFacts(pcId: "pc-1", appId: ScreenDecisions.desktopAppId)
        XCTAssertNil(command(desktop).closeableAppId)
        XCTAssertFalse(command(desktop, PlayOverlayFacts(stillRunningAppId: nil)).isForceCloseEscalated)
    }

    func testTheInputModeButtonNamesTheModeItIsIn() {
        var picture = hades
        picture.sessionInputMode = .desktop
        XCTAssertTrue(command(picture).isDesktopMode)
        XCTAssertEqual(command(picture).inputModeTitle, words.desktopMode)
        picture.sessionInputMode = .game
        XCTAssertFalse(command(picture).isDesktopMode)
        XCTAssertEqual(command(picture).inputModeTitle, words.gameMode)
    }

    func testTheSwitchAppRowsNameEveryAppMarkTheCurrentOneAndShowOnlyWithTheStrip() {
        let apps = [ScreenAppDto(id: "hades", name: "Hades"), ScreenAppDto(id: "unnamed", name: "")]
        let overlay = PlayOverlayFacts(apps: apps)
        let closed = command(hades, overlay)
        XCTAssertTrue(closed.showsSwitchAppControl)
        XCTAssertFalse(closed.showSwitchAppRows)
        XCTAssertEqual(closed.switchApps.map(\.title), ["Hades", "unnamed"], "an app with no name goes by its id")
        XCTAssertEqual(closed.switchApps.map(\.isCurrent), [true, false])
        XCTAssertTrue(command(hades, overlay, strip: true).showSwitchAppRows)

        let empty = command(hades, PlayOverlayFacts(), strip: true)
        XCTAssertFalse(empty.showsSwitchAppControl)
        XCTAssertFalse(empty.showSwitchAppRows, "the strip has nothing to show")
    }

    func testTheSoundBadgeShowsWhenThePCHasSoundThatIsNotHere() {
        let elsewhere = PlayOverlayFacts(soundHere: false, soundSupported: true)
        XCTAssertTrue(command(hades, elsewhere).showSoundBadge)
        XCTAssertFalse(command(hades, PlayOverlayFacts(soundHere: true, soundSupported: true)).showSoundBadge)
        XCTAssertFalse(command(hades, PlayOverlayFacts(soundHere: false, soundSupported: false)).showSoundBadge)
        XCTAssertEqual(command(hades, elsewhere).soundBadgeTitle, words.soundMutedBadge)
        var picture = hades
        picture.audioState = .soundElsewhere
        XCTAssertEqual(command(picture, elsewhere).soundBadgeTitle, words.soundElsewhere)
        XCTAssertTrue(command(hades, PlayOverlayFacts(soundHere: true, soundSupported: true)).soundHere)
        XCTAssertTrue(command(hades, elsewhere).soundSupported)
    }

    func testMoveScreenIsASatellitesAndTheViewersLabelCountsAtLeastOne() {
        XCTAssertTrue(command(hades).showMoveScreen)
        var moonlight = hades
        moonlight.isSatellite = false
        XCTAssertFalse(command(moonlight).showMoveScreen)

        XCTAssertNil(command(hades).viewersLabel, "a PC without multi-stream shows no viewers")
        func viewers(_ count: Int) -> String? {
            command(hades, PlayOverlayFacts(multiStreamFacts: MultiStreamFacts(enabled: true, activeViewerCount: count))).viewersLabel
        }
        XCTAssertEqual(viewers(0), words.singleViewerCount)
        XCTAssertEqual(viewers(1), words.singleViewerCount)
        XCTAssertEqual(viewers(4), words.viewersCount(4))
    }

    func testTheTelemetryButtonNamesTheModeTheHudIsIn() {
        var picture = hades
        XCTAssertEqual(command(picture).telemetryTitle, words.telemetry)
        XCTAssertFalse(command(picture).telemetryEnabled)
        picture.telemetryHudEnabled = true
        picture.telemetryHudMode = .compact
        XCTAssertEqual(command(picture).telemetryTitle, [words.telemetry, words.telemetryCompact].joined(separator: lineSeparator))
        XCTAssertTrue(command(picture).telemetryEnabled)
        picture.telemetryHudMode = .full
        XCTAssertEqual(command(picture).telemetryTitle, [words.telemetry, words.telemetryFull].joined(separator: lineSeparator))
    }
}
