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
        var active = true
        let controller = PlayOverlayController(ticker: ticker, autoHideDuration: 4, isActivePicture: { active })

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
        active = false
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

        controller.setOverlayPaused(true)
        XCTAssertFalse(ticker.running)
        controller.setOverlayPaused(false)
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
}
