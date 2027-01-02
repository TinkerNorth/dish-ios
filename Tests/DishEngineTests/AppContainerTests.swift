// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// The composition root as a whole: what it builds can go again.
@MainActor
final class AppContainerTests: XCTestCase {

    /// Nothing calls a manual shutdown in production, so a container must
    /// deallocate cleanly with its timers armed and zero retain cycles.
    func testAppContainerDeallocatesWithItsTimersArmedAndWithoutShutdown() throws {
        let defaults = try TestDefaults.fresh(self)
        let graceTicker = ManualTicker()
        let debounceTicker = ManualTicker()
        weak var weakContainer: AppContainer?
        weak var weakPlayStore: PlaySessionStore?
        weak var weakConnectionsStore: ConnectionsStore?
        weak var weakScreen: ScreenSessionManager?

        autoreleasepool {
            let container = makeCoordinatorTestContainer(
                defaults: defaults,
                playGraceTicker: graceTicker,
                streamDebounceTicker: debounceTicker
            )
            weakContainer = container
            weakPlayStore = container.playStore
            weakConnectionsStore = container.connectionsStore
            weakScreen = container.screen
            let played = container.poolSatellite("leak-probe")
            _ = container.network.hub.bind(slotId: onScreenSlotId, connectionId: played.id, capabilities: .none, emulateAs: .xboxWireless)
            played.setSessionState(.live)
            container.openGamepad()
            played.setSessionState(.faltering)
            played.onClientChanged?()
            container.network.moonlight.activeVideoHostId = "pc-leak"
            container.playStore.performQuickSettings(.updateDebounced { $0.bitrate = .mbps50 })
            container.connectionsStore.pageAppeared(.connections)
        }

        XCTAssertTrue(graceTicker.running, "the play grace was armed")
        XCTAssertTrue(debounceTicker.running, "the debounce was armed")
        XCTAssertNil(weakContainer, "AppContainer must deallocate with zero retain cycles")
        XCTAssertNil(weakPlayStore, "PlaySessionStore must deallocate with AppContainer")
        XCTAssertNil(weakConnectionsStore, "ConnectionsStore must deallocate with AppContainer")
        XCTAssertNil(weakScreen, "ScreenSessionManager must deallocate with AppContainer")
    }
}
