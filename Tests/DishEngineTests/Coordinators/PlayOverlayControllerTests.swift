// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Deterministic < 1 ms unit tests for `PlayOverlayController` backed by `ManualTicker`.
@MainActor
final class PlayOverlayControllerTests: XCTestCase {

    func testSummonAutoHideAndInteractionResetUseTickerDeterministically() {
        let ticker = ManualTicker()
        let controller = PlayOverlayController(ticker: ticker, autoHideDuration: 4, isActivePicture: { true })

        controller.summon(initialFocus: .leaveStream)
        XCTAssertTrue(controller.isOverlayVisible)
        XCTAssertTrue(ticker.running)
        XCTAssertEqual(ticker.starts.last, 4)

        controller.noteInteraction()
        XCTAssertEqual(ticker.starts.count, 2)
        XCTAssertTrue(controller.isOverlayVisible)

        ticker.fire()
        XCTAssertFalse(controller.isOverlayVisible)
        XCTAssertFalse(ticker.running)

        // When no picture is active (neither Satellite nor Moonlight), auto-hide does not arm.
        controller.bindActivePicture { false }
        controller.summon()
        XCTAssertTrue(controller.isOverlayVisible)
        XCTAssertFalse(ticker.running)
    }

    func testOverlayHoldsAndVoiceOverSuspendAutoHideWithoutFabricatingVisibility() {
        let ticker = ManualTicker()
        let controller = PlayOverlayController(ticker: ticker, autoHideDuration: 4, isActivePicture: { true })

        controller.setVoiceOverActive(true)
        XCTAssertFalse(controller.isOverlayVisible)
        controller.summon()
        XCTAssertTrue(controller.isOverlayVisible)
        XCTAssertFalse(ticker.running, "VoiceOver must hold overlay open")

        controller.setVoiceOverActive(false)
        XCTAssertTrue(ticker.running)

        controller.openSubmenu(.quickSettings, from: .quickSettings)
        XCTAssertFalse(ticker.running, "an open sheet holds the bar")
        controller.closeSubmenu(.quickSettings)
        XCTAssertTrue(ticker.running)

        controller.resetForSessionEnd()
        XCTAssertFalse(controller.isOverlayVisible)
        XCTAssertFalse(ticker.running)
    }

    func testDismissConfirmationIsIdempotentAndPreservesCommandBar() {
        let ticker = ManualTicker()
        let controller = PlayOverlayController(ticker: ticker, autoHideDuration: 4, isActivePicture: { true })

        controller.summon(initialFocus: .closeApp)
        controller.openConfirmation(.closeApp(appId: "hades", appName: "Hades"))
        XCTAssertFalse(ticker.running)
        XCTAssertEqual(controller.stack.activeConfirmation, .closeApp(appId: "hades", appName: "Hades"))

        controller.dismissConfirmation()
        XCTAssertNil(controller.stack.activeConfirmation)
        XCTAssertTrue(controller.isOverlayVisible)
        XCTAssertTrue(ticker.running)

        // Second stale dismissal must never touch the command bar.
        controller.dismissConfirmation()
        XCTAssertTrue(controller.isOverlayVisible)
    }

    func testToggleSubmenuHoldsTheOverlayOpenAndLetsItHideAgainOnceClosed() {
        let ticker = ManualTicker()
        let controller = PlayOverlayController(ticker: ticker, autoHideDuration: 4, isActivePicture: { true })

        controller.summon(initialFocus: .leaveStream)
        controller.toggleSubmenu(.switchApp, from: .switchApp)
        XCTAssertEqual(controller.stack.activeSubmenu, .switchApp)
        XCTAssertFalse(ticker.running, "an open strip holds the overlay")

        controller.toggleSubmenu(.switchApp, from: .switchApp)
        XCTAssertNil(controller.stack.activeSubmenu)
        XCTAssertTrue(controller.isOverlayVisible)
        XCTAssertTrue(ticker.running, "the overlay may hide again once the strip is closed")
    }

    func testTheStoresToggleIntentReachesTheOverlayTheFactsShow() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))

        container.playStore.performOverlay(.toggleSubmenu(.switchApp, from: .switchApp))
        XCTAssertEqual(container.playStore.playOverlayFacts.stack.activeSubmenu, .switchApp)
        XCTAssertEqual(container.playStore.playOverlayFacts.stack.returnFocus, .switchApp)

        container.playStore.performOverlay(.toggleSubmenu(.switchApp, from: .switchApp))
        XCTAssertNil(container.playStore.playOverlayFacts.stack.activeSubmenu)
    }

    func testAHoldNeverFabricatesVisibilityWhenTheOverlayIsHidden() {
        let controller = PlayOverlayController(ticker: ManualTicker(), isActivePicture: { true })
        XCTAssertFalse(controller.isOverlayVisible)
        controller.setHold(.modeSwitch, active: true)
        XCTAssertFalse(controller.isOverlayVisible, "NAV-IOS-5 / NAV-TVOS-4: holding auto-hide must not summon overlay")
        controller.setHold(.modeSwitch, active: false)
        XCTAssertFalse(controller.isOverlayVisible)
    }

    func testToggleDismissPopBackAndPerformCoverAllOverlayIntents() {
        let controller = PlayOverlayController(ticker: ManualTicker(), isActivePicture: { true })
        XCTAssertEqual(PlayOverlayController.defaultAutoHideSeconds, 4)

        controller.toggle()
        XCTAssertTrue(controller.isOverlayVisible)
        controller.toggle()
        XCTAssertFalse(controller.isOverlayVisible)

        controller.perform(.summon(initialFocus: .quickSettings))
        controller.perform(.openSubmenu(.quickSettings, from: .quickSettings))
        controller.perform(.popBack(summonWhenEmpty: false))
        XCTAssertNil(controller.stack.activeSubmenu)
        XCTAssertTrue(controller.isOverlayVisible)

        controller.popBack(summonWhenEmpty: false)
        XCTAssertFalse(controller.isOverlayVisible)

        controller.perform(.toggle)
        controller.perform(.openConfirmation(.closeApp(appId: "a", appName: "A")))
        controller.perform(.dismissConfirmation)
        controller.perform(.closeSubmenu(.quickSettings))
        controller.perform(.setHold(.modeSwitch, active: false))
        controller.perform(.noteInteraction)
        controller.perform(.setVoiceOverActive(false))
        controller.perform(.dismiss)
        controller.dismiss()
        XCTAssertFalse(controller.isOverlayVisible)
    }

    func testHoverKeyboardFocusAndConfirmationPauseAndResumeAutoHideTimer() {
        let ticker = ManualTicker()
        let controller = PlayOverlayController(ticker: ticker, autoHideDuration: 4, isActivePicture: { true })

        controller.summon(initialFocus: .resume)
        XCTAssertTrue(ticker.running, "summoned overlay arms 4 s auto-hide")

        controller.setHold(.hover, active: true)
        XCTAssertFalse(ticker.running, "pointer hover pauses auto-hide")
        controller.setHold(.keyboardFocus, active: true)
        controller.setHold(.hover, active: false)
        XCTAssertFalse(ticker.running, "keyboard focus keeps auto-hide paused after pointer leaves")
        controller.setHold(.keyboardFocus, active: false)
        XCTAssertTrue(ticker.running, "clearing all holds re-arms auto-hide")

        controller.openConfirmation(.closeApp(appId: "hades", appName: "Hades"))
        XCTAssertFalse(ticker.running, "open confirmation pauses auto-hide")
        controller.dismissConfirmation()
        XCTAssertTrue(controller.isOverlayVisible)
        XCTAssertTrue(ticker.running, "dismissing confirmation resumes auto-hide")

        controller.setHold(.modalSheet, active: true)
        XCTAssertFalse(ticker.running, "link-lost modal pauses auto-hide")
        controller.setHold(.modalSheet, active: false)
        XCTAssertTrue(ticker.running)

        ticker.fire()
        XCTAssertFalse(controller.isOverlayVisible, "auto-hide dismisses once unheld timer expires")
    }

    func testClearTransientHoldsAndSceneDeactivationReleaseHoverAndFocusWhileKeepingVoiceOver() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        container.playOverlay.bindActivePicture { true }
        container.playOverlay.summon(initialFocus: .soundBadge)
        container.playOverlay.setHold(.hover, active: true)
        container.playOverlay.setHold(.keyboardFocus, active: true)
        container.playOverlay.setVoiceOverActive(true)

        container.playOverlay.clearTransientHolds()
        XCTAssertEqual(container.playOverlay.stack.holds, [.voiceOver])

        container.playOverlay.setHold(.hover, active: true)
        container.playOverlay.setHold(.keyboardFocus, active: true)
        container.enteredInactive()
        XCTAssertEqual(container.playOverlay.stack.holds, [.voiceOver], "enteredInactive releases stale transient holds")

        container.playOverlay.setHold(.hover, active: true)
        container.enteredBackground()
        XCTAssertEqual(container.playOverlay.stack.holds, [.voiceOver], "enteredBackground releases stale transient holds")
    }
}
