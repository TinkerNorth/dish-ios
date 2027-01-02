// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Synchronization
@testable import DishEngine

/// Records what a link sends, in order, from any thread.
class RecordingPadSender: MoonlightPadSending, @unchecked Sendable {
    enum Sent: Equatable {
        case state(MoonlightInput.PadFrame)
        case arrival(MoonlightInput.PadArrival)
        case replug(UInt8, UInt16, MoonlightInput.PadArrival)
        case touch(UInt8, MoonlightTouchEmission)
        case motion(UInt8, UInt8, Float, Float, Float)
        case battery(UInt8, UInt8, UInt8)
    }

    private let box = Locked<[Sent]>([])

    var sent: [Sent] {
        box.get()
    }

    func take() -> [Sent] {
        let out = box.get()
        box.set([])
        return out
    }

    func sendControllerState(_ frame: MoonlightInput.PadFrame) {
        box.mutate { $0.append(.state(frame)) }
    }

    func sendControllerArrival(_ arrival: MoonlightInput.PadArrival) {
        box.mutate { $0.append(.arrival(arrival)) }
    }

    func sendControllerReplug(number: UInt8, otherPadsMask: UInt16, arrival: MoonlightInput.PadArrival) {
        box.mutate { $0.append(.replug(number, otherPadsMask, arrival)) }
    }

    func sendControllerTouch(controller: UInt8, emission: MoonlightTouchEmission) {
        box.mutate { $0.append(.touch(controller, emission)) }
    }

    func sendControllerMotion(controller: UInt8, type: UInt8, x: Float, y: Float, z: Float) {
        box.mutate { $0.append(.motion(controller, type, x, y, z)) }
    }

    func sendControllerBattery(controller: UInt8, state: UInt8, percentage: UInt8) {
        box.mutate { $0.append(.battery(controller, state, percentage)) }
    }
}

/// A recording sender that also plays the live session: it counts the
/// clock's ticks and remembers being stopped.
final class RecordingLiveSession: RecordingPadSender, MoonlightLiveSession, @unchecked Sendable {
    private let tickCount = Atomic<Int>(0)
    private let stoppedFlag = Atomic<Bool>(false)

    var roundTripMs: Int64? {
        7
    }

    var linkReport: String {
        "recording"
    }

    var ticks: Int {
        tickCount.load(ordering: .acquiring)
    }

    var stopped: Bool {
        stoppedFlag.load(ordering: .acquiring)
    }

    func tick() {
        tickCount.wrappingAdd(1, ordering: .acquiringAndReleasing)
    }

    func stop() {
        stoppedFlag.store(true, ordering: .releasing)
    }
}
