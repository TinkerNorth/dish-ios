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
}
