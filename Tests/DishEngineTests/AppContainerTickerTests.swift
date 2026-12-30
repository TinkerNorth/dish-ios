// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// The root makes the tickers and hands each owner its own: what its seams
/// are given is what the overlay, the screen and the pool keep time on.
@MainActor
final class AppContainerTickerTests: XCTestCase {

    func testTheOverlayHidesOnTheTickerOfItsSeam() throws {
        let overlayTicker = ManualTicker()
        let container = try AppContainer(
            defaults: TestDefaults.fresh(self),
            controllerSource: FakeControllerSource(),
            seams: AppContainerSeams(overlayTicker: overlayTicker)
        )
        container.playOverlay.bindActivePicture { true }

        container.playOverlay.summon()

        XCTAssertEqual(overlayTicker.starts, [PlayOverlayController.defaultAutoHideSeconds])
    }

    func testTheApplyBudgetThePlayGraceAndTheDebounceRunOnTheTickersOfTheirSeams() throws {
        let budget = ManualTicker()
        let grace = ManualTicker()
        let debounce = ManualTicker()
        let container = try makeCoordinatorTestContainer(
            defaults: TestDefaults.fresh(self),
            applyBudgetTicker: budget,
            playGraceTicker: grace,
            streamDebounceTicker: debounce
        )
        let pc = container.poolSatellite("seam-pc").id

        container.controllersStore.bind(slotId: SatelliteModelFixture.pad.id, to: pc)
        XCTAssertEqual(budget.starts, [applyBudgetSeconds], "an apply waiting for its PC")

        container.controllersStore.bind(slotId: onScreenSlotId, to: pc)
        container.openGamepad()
        XCTAssertEqual(grace.starts, [playDisconnectGraceSeconds], "play open on a PC that is not connected")

        container.network.moonlight.activeVideoHostId = pc
        container.playStore.performQuickSettings(.updateDebounced { $0.bitrate = .mbps50 })
        XCTAssertEqual(debounce.starts, [StreamSettingsCoordinator.liveDebounceSeconds], "a stepped live setting")
    }

    func testTheScreenAndThePoolWaitOnTickersTheSeamsFactoryMade() throws {
        let tickers = ManualTickers()
        let container = try AppContainer(
            defaults: TestDefaults.fresh(self),
            controllerSource: FakeControllerSource(),
            seams: AppContainerSeams(makeTicker: tickers.make)
        )

        container.screen.closeWatch.scheduleTransientBannerClear { _ in }
        XCTAssertEqual(
            tickers.running(every: ScreenAppCloseAndWatchCoordinator.bannerClearSeconds).count,
            1,
            "the screen's watch runs on a ticker of the factory"
        )

        container.network.wifi.scheduleRetry("den")
        XCTAssertEqual(
            tickers.running(every: TimeInterval(backoffDelayMs(attempt: 1)) / 1000).count,
            1,
            "the pool's retry runs on a ticker of the factory"
        )
    }
}
