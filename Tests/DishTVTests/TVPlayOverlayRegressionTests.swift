// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishTV
import XCTest

/// Regression proofs for Wave-0 P0/P1 tvOS Play overlay fixes (`IOS-B1`, `IOS-B4`, `IOS-B6`).
final class TVPlayOverlayRegressionTests: XCTestCase {

    func testDismissConfirmationIsIdempotentAndNeverCollapsesCommandBar() {
        var stack = PlayOverlayStack()
        _ = reducePlayOverlay(&stack, .summonCommandBar(initialFocus: .closeApp))
        _ = reducePlayOverlay(&stack, .openConfirmation(.closeApp(appId: "app1", appName: "Hades")))
        XCTAssertTrue(stack.isCommandBarVisible)
        XCTAssertEqual(stack.activeConfirmation, .closeApp(appId: "app1", appName: "Hades"))

        // First dismiss clears the confirmation while preserving the command bar.
        _ = reducePlayOverlay(&stack, .dismissConfirmation)
        XCTAssertTrue(stack.isCommandBarVisible)
        XCTAssertNil(stack.activeConfirmation)

        // Second stale SwiftUI Binding.set(false) call is a strict no-op (never double-pops command bar!).
        _ = reducePlayOverlay(&stack, .dismissConfirmation)
        XCTAssertTrue(stack.isCommandBarVisible, "stale confirmation dismissal must never collapse the command bar")
        XCTAssertNil(stack.activeConfirmation)
    }

    func testForceCloseConfirmationNeverFabricatesCommandBar() {
        var stack = PlayOverlayStack()
        _ = reducePlayOverlay(&stack, .openConfirmation(.forceCloseApp(appId: "app1", appName: "Hades")))
        XCTAssertFalse(stack.isCommandBarVisible)
        XCTAssertEqual(stack.activeConfirmation, .forceCloseApp(appId: "app1", appName: "Hades"))
        XCTAssertTrue(stack.isBlockingRemoteInput)

        _ = reducePlayOverlay(&stack, .popBack(summonWhenEmpty: false))
        XCTAssertFalse(stack.isCommandBarVisible)
        XCTAssertNil(stack.activeConfirmation)
        XCTAssertFalse(stack.isBlockingRemoteInput)
    }

    func testDiscardPendingChangesStacksOverQuickSettingsAndClosesCleanly() {
        var stack = PlayOverlayStack()
        _ = reducePlayOverlay(&stack, .summonCommandBar(initialFocus: .quickSettings))
        _ = reducePlayOverlay(&stack, .openSubmenu(.quickSettings, from: .quickSettings))
        _ = reducePlayOverlay(&stack, .openConfirmation(.discardPendingChanges))
        XCTAssertEqual(stack.activeSubmenu, .quickSettings)
        XCTAssertEqual(stack.activeConfirmation, .discardPendingChanges)

        // Menu/Back pops only the confirmation, leaving Quick Settings open.
        _ = reducePlayOverlay(&stack, .popBack(summonWhenEmpty: false))
        XCTAssertEqual(stack.activeSubmenu, .quickSettings)
        XCTAssertNil(stack.activeConfirmation)

        // Confirming Apply/Discard clears confirmation + closes quickSettings returning to command bar.
        _ = reducePlayOverlay(&stack, .openConfirmation(.discardPendingChanges))
        _ = reducePlayOverlay(&stack, .dismissConfirmation)
        _ = reducePlayOverlay(&stack, .closeSubmenu(.quickSettings))
        XCTAssertNil(stack.activeSubmenu)
        XCTAssertNil(stack.activeConfirmation)
        XCTAssertTrue(stack.isCommandBarVisible)
        XCTAssertEqual(stack.returnFocus, .quickSettings)
    }

    func testChromeOwnershipKeyDistinguishesOverlayDismissWithActionableBanner() {
        let withOverlay = TVChromeOwnershipKey(overlayVisible: true, interactiveChrome: true, bannerActionable: true)
        let bannerOnly = TVChromeOwnershipKey(overlayVisible: false, interactiveChrome: true, bannerActionable: true)
        XCTAssertNotEqual(withOverlay, bannerOnly)
        XCTAssertTrue(withOverlay.chromeOpen)
        XCTAssertFalse(withOverlay.shouldFocusBanner)
        XCTAssertTrue(bannerOnly.chromeOpen)
        XCTAssertTrue(bannerOnly.shouldFocusBanner)
    }

    func testConfirmDialogTitleAndMessageCoverDiscardPendingChanges() {
        let overlay = PlayOverlayFacts()
        XCTAssertFalse(tvConfirmDialogTitle(.discardPendingChanges, picture: ActivePictureFacts(), overlay: overlay).isEmpty)
        XCTAssertFalse(tvConfirmDialogMessage(.discardPendingChanges, overlay: overlay).isEmpty)
    }
}
