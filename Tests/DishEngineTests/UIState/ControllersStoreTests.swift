// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation
import XCTest
@testable import DishEngine

/// The controllers store as the views read it.
@MainActor
final class ControllersStoreTests: XCTestCase {

    /// A second pad that is gone while the first failure still stands
    /// changes whose run the card shows and nothing else.
    func testASecondFailedApplyForAnotherPadIsPublishedThoughItsProgressIsTheSame() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        defer { container.shutdown() }
        let first = container.poolSatellite("apply-first").id
        let second = container.poolSatellite("apply-second").id

        container.controllersStore.bind(slotId: "ghost-1", to: first)
        XCTAssertEqual(
            container.controllersStore.controllersFacts.apply,
            ApplyFact(slotId: "ghost-1", connectionId: first, progress: .failed(.padGone))
        )
        let applyInvalidated = AtomicBool(false)
        withObservationTracking {
            _ = container.controllersStore.controllersFacts.apply
        } onChange: {
            applyInvalidated.set(true)
        }

        container.controllersStore.bind(slotId: "ghost-2", to: second)

        XCTAssertEqual(
            container.controllersStore.controllersFacts.apply,
            ApplyFact(slotId: "ghost-2", connectionId: second, progress: .failed(.padGone))
        )
        XCTAssertTrue(applyInvalidated.get(), "the card must learn that the failure it shows is another pad's")
    }
}
