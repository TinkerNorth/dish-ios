// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// The intents a page reaches through a store it already observes: its own
/// appearance, and "Copy address" on the store that knows the address.
@MainActor
final class StoreIntentHomesTests: XCTestCase {

    func testCopyAddressCopiesWhereThePCIsReachedAndAnUnknownPCCopiesNothing() throws {
        let pasteboard = RecordedPasteboard()
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self), pasteboard: pasteboard)
        let pc = container.poolSatellite("pc-copy")
        let address = try XCTUnwrap(container.connectionsStore.connectionAddressInfo(id: pc.id)).address
        XCTAssertFalse(address.isEmpty)

        container.connectionsStore.copyConnectionAddress("no-such-pc")
        XCTAssertEqual(pasteboard.copies, [], "a PC with no known address copies nothing")

        container.connectionsStore.copyConnectionAddress(pc.id)
        XCTAssertEqual(pasteboard.copies, [address])
    }

    func testEveryStoreThatFrontsAPageReportsItsAppearanceAndItsLeaving() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        let discovery = container.coordinators.discovery
        XCTAssertEqual(discovery.visiblePages, [])

        container.connectionsStore.pageAppeared(.connections)
        container.playStore.pageAppeared(.play)
        container.settingsStore.pageAppeared(.support)
        container.diagnosticsStore.pageAppeared(.diagnostics)
        XCTAssertEqual(discovery.visiblePages, [.connections, .play, .support, .diagnostics])

        container.connectionsStore.pageDisappeared(.connections)
        container.playStore.pageDisappeared(.play)
        container.settingsStore.pageDisappeared(.support)
        container.diagnosticsStore.pageDisappeared(.diagnostics)
        XCTAssertEqual(discovery.visiblePages, [])
    }
}
