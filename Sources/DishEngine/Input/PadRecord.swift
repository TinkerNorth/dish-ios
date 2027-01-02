// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Synchronization

/// What a pad last sent, as the main actor reads it.
package struct LatestInput: Equatable {
    package var raw: GamepadReport?
    package var filtered: GamepadReport?
    package var motion: MotionSample?
    package var touch: TouchpadSample?
    package var reports: UInt64 = 0
}

/// A pad's last report, motion sample and touch, written only by the
/// publishing thread and read by the main actor under a seqlock: the writer
/// makes the sequence odd, stores, and makes it even again; a reader keeps a
/// copy only when the sequence was even and unchanged across its loads. The
/// counts are words of their own.
package final class PadRecord: Sendable {
    private static let readAttempts = 64

    /// Independent single-writer seqlocks so reports (`ThreadRole.input`),
    /// motion (CoreMotion queue), hardware touchpad (`ThreadRole.input`), and
    /// lent phone touchpad (`@MainActor`) never race on the same sequence word.
    private let sequence = Atomic<Int64>(0)
    private let motionSequence = Atomic<Int64>(0)
    private let touchSequence = Atomic<Int64>(0)
    private let lentTouchSequence = Atomic<Int64>(0)
    private let touchClock = Atomic<Int64>(0)
    private let rawLow = Atomic<Int64>(0)
    private let rawHigh = Atomic<Int64>(0)
    private let filteredLow = Atomic<Int64>(0)
    private let filteredHigh = Atomic<Int64>(0)
    private let reportPresent = Atomic<Int64>(0)
    private let motionLow = Atomic<Int64>(0)
    private let motionHigh = Atomic<Int64>(0)
    private let motionPresent = Atomic<Int64>(0)
    private let touchLow = Atomic<Int64>(0)
    private let touchHigh = Atomic<Int64>(0)
    private let touchStamp = Atomic<Int64>(0)
    private let lentTouchLow = Atomic<Int64>(0)
    private let lentTouchHigh = Atomic<Int64>(0)
    private let lentTouchStamp = Atomic<Int64>(0)
    private let reports = Atomic<Int64>(0)
    private let motions = Atomic<Int64>(0)
    private let touches = Atomic<Int64>(0)
    private let lentTouches = Atomic<Int64>(0)

    package init() {}

    package var reportCount: UInt64 {
        UInt64(bitPattern: reports.load(ordering: .relaxed))
    }

    package var motionCount: UInt64 {
        UInt64(bitPattern: motions.load(ordering: .relaxed))
    }

    package var touchCount: UInt64 {
        UInt64(bitPattern: touches.load(ordering: .relaxed)) &+ UInt64(bitPattern: lentTouches.load(ordering: .relaxed))
    }

    func write(raw: GamepadReport, filtered: GamepadReport) {
        let odd = beginWrite(on: sequence)
        rawLow.store(raw.packedLow, ordering: .relaxed)
        rawHigh.store(raw.packedHigh, ordering: .relaxed)
        filteredLow.store(filtered.packedLow, ordering: .relaxed)
        filteredHigh.store(filtered.packedHigh, ordering: .relaxed)
        reportPresent.store(1, ordering: .relaxed)
        endWrite(odd, on: sequence)
        reports.store(reports.load(ordering: .relaxed) &+ 1, ordering: .relaxed)
    }

    func write(motion: MotionSample) {
        let odd = beginWrite(on: motionSequence)
        motionLow.store(motion.packedLow, ordering: .relaxed)
        motionHigh.store(motion.packedHigh, ordering: .relaxed)
        motionPresent.store(1, ordering: .relaxed)
        endWrite(odd, on: motionSequence)
        motions.store(motions.load(ordering: .relaxed) &+ 1, ordering: .relaxed)
    }

    /// Hardware touchpad writer (`ThreadRole.input`), strictly isolated from
    /// `@MainActor` lent touchpad writes.
    func write(touch: TouchpadSample) {
        let stamp = touchClock.wrappingAdd(1, ordering: .relaxed).newValue
        let odd = beginWrite(on: touchSequence)
        touchLow.store(touch.packedLow, ordering: .relaxed)
        touchHigh.store(touch.packedHigh, ordering: .relaxed)
        touchStamp.store(stamp, ordering: .relaxed)
        endWrite(odd, on: touchSequence)
        touches.store(touches.load(ordering: .relaxed) &+ 1, ordering: .relaxed)
    }

    /// Lent phone touchpad / mouse writer (`@MainActor`), strictly isolated
    /// from hardware touchpad writes on `ThreadRole.input`.
    func write(lentTouch: TouchpadSample) {
        let stamp = touchClock.wrappingAdd(1, ordering: .relaxed).newValue
        let odd = beginWrite(on: lentTouchSequence)
        lentTouchLow.store(lentTouch.packedLow, ordering: .relaxed)
        lentTouchHigh.store(lentTouch.packedHigh, ordering: .relaxed)
        lentTouchStamp.store(stamp, ordering: .relaxed)
        endWrite(odd, on: lentTouchSequence)
        lentTouches.store(lentTouches.load(ordering: .relaxed) &+ 1, ordering: .relaxed)
    }

    /// The writer's opening bracket: the sequence goes odd before any store.
    private func beginWrite(on target: borrowing Atomic<Int64>) -> Int64 {
        let odd = target.load(ordering: .relaxed) &+ 1
        target.store(odd, ordering: .relaxed)
        atomicMemoryFence(ordering: .releasing)
        return odd
    }

    /// The closing bracket: even again, released after every store.
    private func endWrite(_ odd: Int64, on target: borrowing Atomic<Int64>) {
        target.store(odd &+ 1, ordering: .releasing)
    }

    /// A consistent copy, or nil when a writer kept the record busy through
    /// every attempt.
    package func read() -> LatestInput? {
        guard var copy = readReport(), let motion = readMotion(), let touch = readTouch() else { return nil }
        copy.motion = motion
        copy.touch = touch
        return copy
    }

    private func readReport() -> LatestInput? {
        var attempt = 0
        while attempt < Self.readAttempts {
            let before = sequence.load(ordering: .acquiring)
            if before & 1 == 0 {
                let copy = loadReportFields()
                atomicMemoryFence(ordering: .acquiring)
                if sequence.load(ordering: .relaxed) == before {
                    return copy
                }
            }
            sched_yield()
            attempt += 1
        }
        return nil
    }

    private func readMotion() -> MotionSample?? {
        var attempt = 0
        while attempt < Self.readAttempts {
            let before = motionSequence.load(ordering: .acquiring)
            if before & 1 == 0 {
                let sample: MotionSample? = motionPresent.load(ordering: .relaxed) != 0
                    ? MotionSample(packedLow: motionLow.load(ordering: .relaxed), high: motionHigh.load(ordering: .relaxed))
                    : nil
                atomicMemoryFence(ordering: .acquiring)
                if motionSequence.load(ordering: .relaxed) == before {
                    return .some(sample)
                }
            }
            sched_yield()
            attempt += 1
        }
        return nil
    }

    private func readTouch() -> TouchpadSample?? {
        guard let hw = readTouchLane(seq: touchSequence, low: touchLow, high: touchHigh, stamp: touchStamp),
              let lent = readTouchLane(seq: lentTouchSequence, low: lentTouchLow, high: lentTouchHigh, stamp: lentTouchStamp) else
        {
            return nil
        }
        if hw.stamp == 0, lent.stamp == 0 {
            return .some(nil)
        }
        return .some(hw.stamp >= lent.stamp ? hw.sample : lent.sample)
    }

    private func readTouchLane(
        seq: borrowing Atomic<Int64>,
        low: borrowing Atomic<Int64>,
        high: borrowing Atomic<Int64>,
        stamp: borrowing Atomic<Int64>
    ) -> (sample: TouchpadSample?, stamp: Int64)? {
        var attempt = 0
        while attempt < Self.readAttempts {
            let before = seq.load(ordering: .acquiring)
            if before & 1 == 0 {
                let seenStamp = stamp.load(ordering: .relaxed)
                let sample: TouchpadSample? = seenStamp != 0
                    ? TouchpadSample(packedLow: low.load(ordering: .relaxed), high: high.load(ordering: .relaxed))
                    : nil
                atomicMemoryFence(ordering: .acquiring)
                if seq.load(ordering: .relaxed) == before {
                    return (sample, seenStamp)
                }
            }
            sched_yield()
            attempt += 1
        }
        return nil
    }

    private func loadReportFields() -> LatestInput {
        var input = LatestInput(reports: reportCount)
        if reportPresent.load(ordering: .relaxed) != 0 {
            input.raw = GamepadReport(packedLow: rawLow.load(ordering: .relaxed), high: rawHigh.load(ordering: .relaxed))
            input.filtered = GamepadReport(packedLow: filteredLow.load(ordering: .relaxed), high: filteredHigh.load(ordering: .relaxed))
        }
        return input
    }
}

// MARK: - The record's packing: each value as two words, bit for bit

private func field(_ value: Int16, at shift: Int64) -> Int64 {
    Int64(UInt16(bitPattern: value)) << shift
}

private func int16(_ word: Int64, at shift: Int64) -> Int16 {
    Int16(bitPattern: UInt16(truncatingIfNeeded: word >> shift))
}

extension GamepadReport {
    var packedLow: Int64 {
        Int64(buttons) | Int64(lt) << 16 | Int64(rt) << 24 | field(lx, at: 32) | field(ly, at: 48)
    }

    var packedHigh: Int64 {
        field(rx, at: 0) | field(ry, at: 16) | Int64(extButtons) << 32
    }

    init(packedLow low: Int64, high: Int64) {
        self.init(
            buttons: UInt16(truncatingIfNeeded: low),
            lt: UInt8(truncatingIfNeeded: low >> 16),
            rt: UInt8(truncatingIfNeeded: low >> 24),
            lx: int16(low, at: 32),
            ly: int16(low, at: 48),
            rx: int16(high, at: 0),
            ry: int16(high, at: 16),
            extButtons: UInt32(truncatingIfNeeded: high >> 32)
        )
    }
}

extension MotionSample {
    var packedLow: Int64 {
        field(gyroX, at: 0) | field(gyroY, at: 16) | field(gyroZ, at: 32) | field(accelX, at: 48)
    }

    var packedHigh: Int64 {
        field(accelY, at: 0) | field(accelZ, at: 16)
    }

    init(packedLow low: Int64, high: Int64) {
        self.init(
            gyroX: int16(low, at: 0),
            gyroY: int16(low, at: 16),
            gyroZ: int16(low, at: 32),
            accelX: int16(low, at: 48),
            accelY: int16(high, at: 0),
            accelZ: int16(high, at: 16)
        )
    }
}

extension TouchpadSample {
    var packedLow: Int64 {
        field(finger0.x, at: 0) | field(finger0.y, at: 16) | field(finger1.x, at: 32) | field(finger1.y, at: 48)
    }

    var packedHigh: Int64 {
        (finger0.active ? 1 : 0) | Int64(finger0.id) << 1 | (finger1.active ? 1 << 9 : 0) | Int64(finger1.id) << 10
            | (buttonPressed ? 1 << 18 : 0)
    }

    init(packedLow low: Int64, high: Int64) {
        self.init(
            finger0: TouchpadFinger(
                active: high & 1 != 0,
                id: UInt8(truncatingIfNeeded: high >> 1),
                x: int16(low, at: 0),
                y: int16(low, at: 16)
            ),
            finger1: TouchpadFinger(
                active: high & 1 << 9 != 0,
                id: UInt8(truncatingIfNeeded: high >> 10),
                x: int16(low, at: 32),
                y: int16(low, at: 48)
            ),
            buttonPressed: high & 1 << 18 != 0
        )
    }
}

extension GamepadInputProcessor.Deadzones {
    var packed: Int64 {
        field(stickFlat, at: 0) | Int64(triggerFlat) << 16
    }

    init(packed word: Int64) {
        self.init(stickFlat: int16(word, at: 0), triggerFlat: UInt8(truncatingIfNeeded: word >> 16))
    }
}
