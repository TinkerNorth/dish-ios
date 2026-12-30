// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// What a PC's screen grant remembers of its apps.
@MainActor
final class ScreenGrantStoreTests: XCTestCase {

    func testScreenGrantStoreNeverPersistsHiddenApps() throws {
        let defaults = try TestDefaults.fresh(self)
        let store = ScreenGrantStore(defaults: defaults)
        store.recordApps([
            ScreenAppDto(id: "desktop", kind: "desktop", name: "Desktop", hidden: false),
            ScreenAppDto(id: "secret", kind: "game", name: "Hidden Tool", hidden: true),
            ScreenAppDto(id: "hades2", kind: "game", name: "Hades II", hidden: false)
        ], for: "pc-1")

        XCTAssertEqual(store.rememberedApps(for: "pc-1").map(\.id), ["desktop", "hades2"])
        let reloaded = ScreenGrantStore(defaults: defaults)
        XCTAssertEqual(reloaded.rememberedApps(for: "pc-1").map(\.id), ["desktop", "hades2"])
    }
}
