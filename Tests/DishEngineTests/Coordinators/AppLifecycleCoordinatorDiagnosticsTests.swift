// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// A page that shows live readings keeps the diagnostics ticking while it
/// is on screen.
@MainActor
final class AppLifecycleCoordinatorDiagnosticsTests: XCTestCase {

    private let dualSense = ControllerSlot(
        id: "pad-ds",
        name: "DualSense Wireless Controller",
        link: .bluetooth,
        capabilities: ControllerCapabilities(hasMotion: true, hasTouchpad: true, hasRumble: true, hasLightbar: true, hasBattery: true),
        battery: BatteryReading(level: 80, state: .discharging),
        family: .dualSense
    )

    private func makeContainer(pads: [ControllerSlot] = []) throws -> (AppContainer, FakeControllerSource, UserDefaults, ManualTicker) {
        let defaults = try TestDefaults.fresh(self)
        let source = FakeControllerSource(slots: pads)
        let diagTicker = ManualTicker()
        let container = makeCoordinatorTestContainer(defaults: defaults, diagnosticsTicker: diagTicker, source: source)
        return (container, source, defaults, diagTicker)
    }

    func testPcDetailPageTicksDiagnosticsWhileVisible() throws {
        let (container, _, _, diagTicker) = try makeContainer(pads: [dualSense])
        XCTAssertFalse(diagTicker.running)
        container.connectionsStore.pageAppeared(.pcDetail)
        XCTAssertTrue(diagTicker.running)
        container.connectionsStore.pageDisappeared(.pcDetail)
        XCTAssertFalse(diagTicker.running)
    }
}
