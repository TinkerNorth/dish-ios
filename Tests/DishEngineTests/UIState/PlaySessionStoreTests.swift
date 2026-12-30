// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation
import Synchronization
import XCTest
@testable import DishEngine

/// The play store as the views read it: each slice is told of its own
/// changes and of no other's, and each intent reaches its coordinator.
@MainActor
final class PlaySessionStoreTests: XCTestCase {

    func testActivePictureFactsDoesNotObservePlayOverlayMutations() throws {
        let defaults = try TestDefaults.fresh(self)
        let container = makeCoordinatorTestContainer(defaults: defaults)
        defer { container.shutdown() }

        let invalidated = Mutex(false)
        withObservationTracking {
            _ = container.playStore.activePictureFacts
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        container.playStore.performOverlay(.summon(initialFocus: nil))
        XCTAssertFalse(
            invalidated.withLock { $0 },
            "activePictureFacts must stay isolated from PlayOverlayController mutations"
        )
    }
}
