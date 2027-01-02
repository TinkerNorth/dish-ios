// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Observation

/// The seam to the pads attached to this iPhone: the slots it lists, the
/// processor that owns each pad's feed, and the queue that drives the pads'
/// actuators. `GameControllerInput` is the production source; a test that
/// cannot build a `GCController` hands the model a source of its own.
@MainActor
package protocol ControllerSource: AnyObject {
    var slots: [ControllerSlot] { get }
    var processor: GamepadInputProcessor { get }
    var feedback: PadFeedback { get }
}

/// Inert controller source for headless tests and previews; never subscribes to `GCController`.
@MainActor
@Observable
package final class InertControllerSource: ControllerSource {
    private struct InertActuators: FeedbackActuators {
        func rumble(_: String, strong _: UInt16, weak _: UInt16, durationMs _: UInt16) {}
        func lightbar(_: String, red _: UInt8, green _: UInt8, blue _: UInt8) {}
        func triggerEffects(_: String, left _: [UInt8], right _: [UInt8]) {}
        func playerLeds(_: String, player _: Int) {}
        func triggerRumble(_: String, left _: UInt16, right _: UInt16, durationMs _: UInt16) {}
        func idleState(_: String) -> PadIdleState {
            .none
        }
    }

    package let slots: [ControllerSlot] = []
    @ObservationIgnored package let processor = GamepadInputProcessor()
    @ObservationIgnored package let feedback = PadFeedback(
        actuators: InertActuators(),
        queue: DispatchSerialQueue(label: "com.tinkernorth.dish.inert-feedback")
    )

    package init() {}
}
