// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

/// Verifies the pure LIFO `PlayOverlayStack` reducer (`arch/03`, `NAV-IOS-1..5`, `NAV-TVOS-1..4`).
final class PlayOverlayStackTests: XCTestCase {

    func testPopBackUnwindsLifoAndRestoresOpeningFocusControl() {
        var stack = PlayOverlayStack()
        XCTAssertEqual(reducePlayOverlay(&stack, .summonCommandBar(initialFocus: .leaveStream)), .armAutoHide)
        XCTAssertTrue(stack.isCommandBarVisible)
        XCTAssertEqual(stack.returnFocus, .leaveStream)

        XCTAssertEqual(reducePlayOverlay(&stack, .openSubmenu(.audioStream, from: .sound)), .cancelAutoHide)
        XCTAssertEqual(stack.activeSubmenu, .audioStream)
        XCTAssertFalse(stack.shouldAutoHideTimerRun)

        XCTAssertEqual(reducePlayOverlay(&stack, .openConfirmation(.closeApp(appId: "g1", appName: "Hades"))), .cancelAutoHide)
        XCTAssertNotNil(stack.activeConfirmation)

        // First back pops ONLY confirmation.
        XCTAssertEqual(reducePlayOverlay(&stack, .popBack(summonWhenEmpty: true)), .cancelAutoHide)
        XCTAssertNil(stack.activeConfirmation)
        XCTAssertEqual(stack.activeSubmenu, .audioStream)

        // Second back pops ONLY submenu and restores returnFocus to .sound.
        XCTAssertEqual(reducePlayOverlay(&stack, .popBack(summonWhenEmpty: true)), .armAutoHide)
        XCTAssertNil(stack.activeSubmenu)
        XCTAssertTrue(stack.isCommandBarVisible)
        XCTAssertEqual(stack.returnFocus, .sound)

        // Third back hides command bar.
        XCTAssertEqual(reducePlayOverlay(&stack, .popBack(summonWhenEmpty: true)), .cancelAutoHide)
        XCTAssertFalse(stack.isCommandBarVisible)
        XCTAssertTrue(stack.isEmpty)

        // Fourth back on empty stack summons when summonWhenEmpty == true (tvOS Menu).
        XCTAssertEqual(reducePlayOverlay(&stack, .popBack(summonWhenEmpty: true, defaultFocus: .leaveStream)), .armAutoHide)
        XCTAssertTrue(stack.isCommandBarVisible)
        XCTAssertEqual(stack.returnFocus, .leaveStream)
    }

    func testSetHoldAndConfirmationNeverFabricateCommandBarVisibility() {
        var stack = PlayOverlayStack()
        XCTAssertFalse(stack.isCommandBarVisible)

        XCTAssertEqual(reducePlayOverlay(&stack, .setHold(.voiceOver, active: true)), .cancelAutoHide)
        XCTAssertFalse(stack.isCommandBarVisible, "NAV-IOS-5 / NAV-TVOS-4: hold must NEVER force overlay visible")

        XCTAssertEqual(reducePlayOverlay(&stack, .setHold(.voiceOver, active: false)), .cancelAutoHide)
        XCTAssertFalse(stack.isCommandBarVisible)

        XCTAssertEqual(reducePlayOverlay(&stack, .openConfirmation(.forceCloseApp(appId: "g1", appName: "Hades"))), .cancelAutoHide)
        XCTAssertFalse(stack.isCommandBarVisible)
        XCTAssertTrue(stack.isBlockingRemoteInput)
    }

    func testAutoHideIgnoredWhileHeldAndSessionEndedPreservesVoiceOverHold() {
        var stack = PlayOverlayStack()
        _ = reducePlayOverlay(&stack, .summonCommandBar())
        _ = reducePlayOverlay(&stack, .setHold(.voiceOver, active: true))

        XCTAssertEqual(reducePlayOverlay(&stack, .autoHideFired), .none)
        XCTAssertTrue(stack.isCommandBarVisible, "Auto-hide must pause while VoiceOver hold is active")

        XCTAssertEqual(reducePlayOverlay(&stack, .sessionEnded), .cancelAutoHide)
        XCTAssertFalse(stack.isCommandBarVisible)
        XCTAssertTrue(stack.layers.isEmpty)
        XCTAssertEqual(stack.holds, [.voiceOver])
    }

    func testToggleSubmenuOpensItAndTheSameControlTakesTheTopLayerOffAgain() {
        var stack = PlayOverlayStack()
        _ = reducePlayOverlay(&stack, .summonCommandBar(initialFocus: .leaveStream))

        XCTAssertEqual(reducePlayOverlay(&stack, .toggleSubmenu(.switchApp, from: .switchApp)), .cancelAutoHide)
        XCTAssertEqual(stack.activeSubmenu, .switchApp)
        XCTAssertEqual(stack.returnFocus, .switchApp)

        XCTAssertEqual(reducePlayOverlay(&stack, .toggleSubmenu(.switchApp, from: .switchApp)), .armAutoHide)
        XCTAssertNil(stack.activeSubmenu, "the control that opened the strip closes it")
        XCTAssertTrue(stack.isCommandBarVisible, "the command bar stays, as after Back")
        XCTAssertEqual(stack.returnFocus, .switchApp)
    }

    func testToggleSubmenuReplacesAnotherSubmenuAndPopsOnlyAConfirmationAboveItsOwn() {
        var stack = PlayOverlayStack()
        _ = reducePlayOverlay(&stack, .summonCommandBar())
        _ = reducePlayOverlay(&stack, .openSubmenu(.audioStream, from: .sound))

        XCTAssertEqual(reducePlayOverlay(&stack, .toggleSubmenu(.switchApp, from: .switchApp)), .cancelAutoHide)
        XCTAssertEqual(stack.activeSubmenu, .switchApp, "another submenu is replaced, not closed")
        XCTAssertEqual(stack.layers.count, 1)

        _ = reducePlayOverlay(&stack, .openConfirmation(.closeApp(appId: "g1", appName: "Hades")))
        XCTAssertEqual(reducePlayOverlay(&stack, .toggleSubmenu(.switchApp, from: .switchApp)), .cancelAutoHide)
        XCTAssertNil(stack.activeConfirmation, "the top layer goes first, as Back takes it")
        XCTAssertEqual(stack.activeSubmenu, .switchApp)
    }

    func testCloseSubmenuIsIdempotentAndPreservesVisibleCommandBar() {
        var stack = PlayOverlayStack()
        _ = reducePlayOverlay(&stack, .summonCommandBar(initialFocus: .leaveStream))
        _ = reducePlayOverlay(&stack, .openSubmenu(.audioStream, from: .sound))
        XCTAssertEqual(stack.activeSubmenu, .audioStream)

        // Simulates Done button + SwiftUI sheet `isPresented = false` both firing closeSubmenu.
        XCTAssertEqual(reducePlayOverlay(&stack, .closeSubmenu(.audioStream)), .armAutoHide)
        XCTAssertNil(stack.activeSubmenu)
        XCTAssertTrue(stack.isCommandBarVisible)

        XCTAssertEqual(reducePlayOverlay(&stack, .closeSubmenu(.audioStream)), .armAutoHide)
        XCTAssertNil(stack.activeSubmenu)
        XCTAssertTrue(stack.isCommandBarVisible, "Duplicate closeSubmenu must never dismiss the command overlay")
    }

    func testPlayOverlayHoldStateAggregatesTopBarDockHoverAndKeyboardFocus() {
        var holds = PlayOverlayHoldState()
        XCTAssertFalse(holds.hoverHeld)
        XCTAssertFalse(holds.keyboardFocusHeld)

        holds.setTopBarHovered(true)
        XCTAssertTrue(holds.hoverHeld)
        holds.setDockHovered(true)
        holds.setTopBarHovered(false)
        XCTAssertTrue(holds.hoverHeld, "leaving top bar while still hovering dock keeps hover hold active")
        holds.setDockHovered(false)
        XCTAssertFalse(holds.hoverHeld)

        holds.setFocusedControl(.quickSettings)
        XCTAssertTrue(holds.keyboardFocusHeld)
        holds.setFocusedControl(nil)
        XCTAssertFalse(holds.keyboardFocusHeld)

        holds.setTopBarHovered(true)
        holds.setFocusedControl(.resume)
        holds.clearAll()
        XCTAssertFalse(holds.hoverHeld)
        XCTAssertFalse(holds.keyboardFocusHeld)
    }

    func testDismissAllAndPopBackClearTransientHoldsWhilePreservingVoiceOverAndModal() {
        var stack = PlayOverlayStack()
        _ = reducePlayOverlay(&stack, .summonCommandBar(initialFocus: .resume))
        _ = reducePlayOverlay(&stack, .setHold(.hover, active: true))
        _ = reducePlayOverlay(&stack, .setHold(.keyboardFocus, active: true))
        _ = reducePlayOverlay(&stack, .setHold(.voiceOver, active: true))
        _ = reducePlayOverlay(&stack, .setHold(.modalSheet, active: true))

        XCTAssertEqual(reducePlayOverlay(&stack, .dismissAll), .cancelAutoHide)
        XCTAssertEqual(stack.holds, [.voiceOver, .modalSheet], "dismissAll clears transient hover/focus holds only")

        _ = reducePlayOverlay(&stack, .setHold(.voiceOver, active: false))
        _ = reducePlayOverlay(&stack, .setHold(.modalSheet, active: false))
        XCTAssertEqual(reducePlayOverlay(&stack, .summonCommandBar()), .armAutoHide, "re-summon arms auto-hide cleanly")

        _ = reducePlayOverlay(&stack, .setHold(.hover, active: true))
        _ = reducePlayOverlay(&stack, .setHold(.keyboardFocus, active: true))
        XCTAssertEqual(reducePlayOverlay(&stack, .popBack(summonWhenEmpty: false)), .cancelAutoHide)
        XCTAssertTrue(stack.holds.isEmpty, "collapsing the command bar via popBack also clears transient holds")
    }
}
