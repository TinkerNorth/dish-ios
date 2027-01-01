// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Narrow-fake suite for `PlayDesktopInputCoordinator`: mode resolution and
/// toggling, ownership arbitration, hardware/virtual mouse lifecycle, and
/// desktop input forwarding intents.
@MainActor
final class PlayDesktopInputCoordinatorTests: XCTestCase {

    private func makeRig() throws -> (
        desktop: PlayDesktopInputCoordinator,
        network: NetworkStack,
        screen: ScreenSessionManager,
        overlay: PlayOverlayController
    ) {
        let defaults = try TestDefaults.fresh(self)
        let pads = ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad]), defaults: defaults)
        let network = TestNetwork.stack(defaults: defaults)
        let screen = ScreenSessionManager.quiet()
        let overlay = PlayOverlayController(ticker: ManualTicker())
        let desktop = PlayDesktopInputCoordinator(pads: pads, network: network, screen: screen, playOverlay: overlay)
        desktop.readPlatformFamily = { .iPhone }
        desktop.readIsSceneActive = { true }
        return (desktop, network, screen, overlay)
    }

    func testSessionInputModeResolvesExplicitThenMoonlightThenSatellite() throws {
        let rig = try makeRig()
        let mlId = "moonlight:10.0.0.5"
        rig.network.moonlight.activeVideoHostId = mlId
        rig.network.moonlight.activeVideoAppName = "Desktop"
        XCTAssertEqual(rig.desktop.activePictureStreamPcId, mlId)
        XCTAssertEqual(rig.desktop.sessionInputMode(for: mlId), .desktop)

        rig.desktop.setSessionInputMode(.game, for: mlId)
        XCTAssertEqual(rig.desktop.sessionInputMode(for: mlId), .game)
        XCTAssertEqual(rig.desktop.sessionInputModes.state[mlId], .game)

        rig.desktop.toggleSessionInputMode(for: mlId)
        XCTAssertEqual(rig.desktop.sessionInputMode(for: mlId), .desktop)

        rig.desktop.clearExplicitSessionInputMode(for: mlId)
        XCTAssertNil(rig.desktop.sessionInputModes.state[mlId])
        XCTAssertEqual(rig.desktop.resolveSatelliteInputMode(pcId: "sat", fact: nil, isDesktop: true), .desktop)
        XCTAssertEqual(rig.desktop.resolveSatelliteInputMode(pcId: "sat", fact: nil, isDesktop: false), .game)
    }

    func testOwnershipReconciliationAndHardwareLifecycle() throws {
        let rig = try makeRig()
        rig.desktop.readPlatformFamily = { .tvOS }
        let focusedPlan = rig.desktop.reconcileInputOwnership(tvOverlayOrShellFocused: true)
        XCTAssertFalse(focusedPlan.desktopVirtualMouseEnabled)

        rig.desktop.setTvOverlayOrShellFocused(false)
        var toggledKeyboard = 0
        rig.desktop.setDesktopVirtualMouseKeyboardHandler { toggledKeyboard += 1 }
        rig.desktop.desktopVirtualMouse.onToggleKeyboard?()
        XCTAssertEqual(toggledKeyboard, 1)

        rig.desktop.startHardwareKeyboardMouse()
        rig.desktop.setHardwareOverlayVisible(true)
        XCTAssertTrue(rig.desktop.hardwareInput.overlayVisibleWord.get())
        rig.desktop.stopHardwareKeyboardMouse()
        XCTAssertFalse(rig.desktop.hardwareInput.overlayVisibleWord.get())
        rig.desktop.teardownForLeavePlayCover()
    }

    func testPerformHandlesEveryDesktopInputIntentWithoutCrashingWhenUnconnected() throws {
        let rig = try makeRig()
        rig.desktop.perform(.keyboard(down: true, hidUsage: 4, modifiers: 0))
        rig.desktop.perform(.text("hi"))
        rig.desktop.perform(.pointerAbs(xNorm: 0.5, yNorm: 0.5, buttons: 1))
        rig.desktop.perform(.pointerRel(dx: 5, dy: -5, buttons: 0, scrollV: 0, scrollH: 0))
        rig.desktop.perform(.touch([Protocol7Wire.TouchContact(pointerId: 1, eventType: 1, xNorm: 1000, yNorm: 2000)]))
        rig.desktop.perform(.pen(Protocol7Wire.PenEvent(eventType: 1, xNorm: 3000, yNorm: 4000, pressure: 0)))
        rig.desktop.perform(.toggleSessionInputMode)
        rig.desktop.perform(.startHardware)
        rig.desktop.perform(.setHardwareOverlayVisible(false))
        rig.desktop.perform(.setTvOverlayOrShellFocused(true))
        rig.desktop.perform(.setVirtualMouseKeyboardHandler(nil))
        rig.desktop.perform(.stopHardware)

        rig.desktop.sendDesktopKeyboard(down: false, hidUsage: 4)
        rig.desktop.sendDesktopText("")
        rig.desktop.sendDesktopPointerAbs(xNorm: 0, yNorm: 0)
        rig.desktop.sendDesktopPointerRel(dx: 0, dy: 0)
        rig.desktop.sendDesktopTouch([])
        rig.desktop.sendDesktopPen(Protocol7Wire.PenEvent(eventType: 1, xNorm: 0, yNorm: 0, pressure: 0))
    }
}
