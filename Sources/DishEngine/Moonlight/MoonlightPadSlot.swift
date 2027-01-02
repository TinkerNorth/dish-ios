// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Synchronization

/// Immutable routing snapshot borrowed wait-free by hot input and UDP threads.
final class MoonlightLinkSnapshot: Sendable {
    let sender: (any MoonlightPadSending)?
    let activeMask: UInt16
    let slotIds: [String?]

    init(
        sender: (any MoonlightPadSending)? = nil,
        activeMask: UInt16 = 0,
        slotIds: [String?] = [String?](repeating: nil, count: MoonlightProtocol.maxPads)
    ) {
        self.sender = sender
        self.activeMask = activeMask
        self.slotIds = slotIds
    }

    func number(for slotId: String) -> UInt8? {
        var idx = 0
        while idx < slotIds.count {
            if slotIds[idx] == slotId {
                return UInt8(idx)
            }
            idx += 1
        }
        return nil
    }

    func slotId(for controller: UInt8) -> String? {
        let idx = Int(controller)
        guard idx >= 0, idx < slotIds.count else { return nil }
        return slotIds[idx]
    }
}

/// Lock-free per-controller hot state (at most 4 per Moonlight session).
final class LockFreePadSlot: Sendable {
    private static let clickUnknown = 0
    private static let clickUp = 1
    private static let clickDown = 2
    private static let noMotionSent = Int64.min

    let number: UInt8
    let sentCount = Atomic<Int>(0)
    private let lastReportSeq = Atomic<Int>(0)
    private let lastReportLow = Atomic<Int64>(0)
    private let lastReportHigh = Atomic<Int64>(0)
    private let lastReportPresent = Atomic<Int64>(0)
    private let clickState = Atomic<Int>(clickUnknown)
    private let finger0Word = Atomic<Int64>(0)
    private let finger1Word = Atomic<Int64>(0)
    private let gyroRateHz = Atomic<UInt16>(0)
    private let accelRateHz = Atomic<UInt16>(0)
    private let gyroLastSentNs = Atomic<Int64>(noMotionSent)
    private let accelLastSentNs = Atomic<Int64>(noMotionSent)

    init(number: Int) {
        self.number = UInt8(number)
    }

    func resetHostState(resetCount: Bool) {
        gyroRateHz.store(0, ordering: .releasing)
        accelRateHz.store(0, ordering: .releasing)
        gyroLastSentNs.store(Self.noMotionSent, ordering: .releasing)
        accelLastSentNs.store(Self.noMotionSent, ordering: .releasing)
        clickState.store(Self.clickUnknown, ordering: .releasing)
        finger0Word.store(0, ordering: .releasing)
        finger1Word.store(0, ordering: .releasing)
        let odd = lastReportSeq.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
        atomicMemoryFence(ordering: .releasing)
        lastReportPresent.store(0, ordering: .relaxed)
        lastReportLow.store(0, ordering: .relaxed)
        lastReportHigh.store(0, ordering: .relaxed)
        lastReportSeq.store(odd &+ 1, ordering: .releasing)
        if resetCount {
            sentCount.store(0, ordering: .releasing)
        }
    }

    func recordReport(_ report: GamepadReport, activeMask: UInt16) -> MoonlightInput.PadFrame {
        let odd = lastReportSeq.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
        atomicMemoryFence(ordering: .releasing)
        lastReportLow.store(report.packedLow, ordering: .relaxed)
        lastReportHigh.store(report.packedHigh, ordering: .relaxed)
        lastReportPresent.store(1, ordering: .relaxed)
        lastReportSeq.store(odd &+ 1, ordering: .releasing)
        sentCount.wrappingAdd(1, ordering: .relaxed)
        let clickHeld = clickState.load(ordering: .acquiring) == Self.clickDown
        return Self.makeFrame(number: number, activeMask: activeMask, report: report, clickHeld: clickHeld)
    }

    func applyTouch(_ sample: TouchpadSample, activeMask: UInt16, emit: (MoonlightInput.PadFrame?, MoonlightTouchEmission?) -> Void) {
        let desiredClick = sample.buttonPressed ? Self.clickDown : Self.clickUp
        let previousClick = clickState.exchange(desiredClick, ordering: .acquiringAndReleasing)
        if previousClick != desiredClick {
            sentCount.wrappingAdd(1, ordering: .relaxed)
            let last = readLastReport() ?? .released
            let replay = Self.makeFrame(number: number, activeMask: activeMask, report: last, clickHeld: sample.buttonPressed)
            emit(replay, nil)
        }
        diffFinger(word: finger0Word, contact: sample.finger0) { emission in
            emit(nil, emission)
        }
        diffFinger(word: finger1Word, contact: sample.finger1) { emission in
            emit(nil, emission)
        }
    }

    func setMotionRequest(rateHz: UInt16, type: UInt8) {
        if type == MoonlightMotionType.gyro {
            gyroRateHz.store(rateHz, ordering: .releasing)
            if rateHz == 0 {
                gyroLastSentNs.store(Self.noMotionSent, ordering: .releasing)
            }
        } else if type == MoonlightMotionType.accelerometer {
            accelRateHz.store(rateHz, ordering: .releasing)
            if rateHz == 0 {
                accelLastSentNs.store(Self.noMotionSent, ordering: .releasing)
            }
        }
    }

    var motionWanted: Bool {
        gyroRateHz.load(ordering: .acquiring) != 0 || accelRateHz.load(ordering: .acquiring) != 0
    }

    func shouldSendGyro(nowNs: Int64) -> Bool {
        shouldSendMotion(rateWord: gyroRateHz, lastSentWord: gyroLastSentNs, nowNs: nowNs)
    }

    func shouldSendAccel(nowNs: Int64) -> Bool {
        shouldSendMotion(rateWord: accelRateHz, lastSentWord: accelLastSentNs, nowNs: nowNs)
    }

    private func shouldSendMotion(rateWord: borrowing Atomic<UInt16>, lastSentWord: borrowing Atomic<Int64>, nowNs: Int64) -> Bool {
        let rate = rateWord.load(ordering: .acquiring)
        guard rate > 0 else { return false }
        let interval = 1_000_000_000 / Int64(rate)
        var last = lastSentWord.load(ordering: .acquiring)
        while true {
            if last != Self.noMotionSent, nowNs - last < interval {
                return false
            }
            let (ok, observed) = lastSentWord.compareExchange(expected: last, desired: nowNs, ordering: .acquiringAndReleasing)
            if ok {
                return true
            }
            last = observed
        }
    }

    private func readLastReport() -> GamepadReport? {
        var attempt = 0
        while attempt < 32 {
            let before = lastReportSeq.load(ordering: .acquiring)
            if (before & 1) == 0 {
                let present = lastReportPresent.load(ordering: .relaxed) != 0
                let report: GamepadReport? = present
                    ? GamepadReport(
                        packedLow: lastReportLow.load(ordering: .relaxed),
                        high: lastReportHigh.load(ordering: .relaxed)
                    )
                    : nil
                atomicMemoryFence(ordering: .acquiring)
                if lastReportSeq.load(ordering: .relaxed) == before {
                    return report
                }
            }
            attempt += 1
        }
        return nil
    }

    private func diffFinger(word: borrowing Atomic<Int64>, contact: TouchpadFinger, emit: (MoonlightTouchEmission) -> Void) {
        let nextPacked = Self.packFinger(contact)
        let prevPacked = word.exchange(nextPacked, ordering: .acquiringAndReleasing)
        let prev = Self.unpackFinger(prevPacked)
        let nextX = MoonlightTelemetry.touchNormalized(contact.x)
        let nextY = MoonlightTelemetry.touchNormalized(contact.y)
        let prevX = MoonlightTelemetry.touchNormalized(prev.x)
        let prevY = MoonlightTelemetry.touchNormalized(prev.y)
        switch (prev.active, contact.active) {
        case (false, true):
            emit(MoonlightTouchEmission(event: MoonlightTouchEvent.down, pointerId: UInt32(contact.id), x: nextX, y: nextY, pressure: 1))
        case (true, false):
            emit(MoonlightTouchEmission(event: MoonlightTouchEvent.up, pointerId: UInt32(prev.id), x: prevX, y: prevY, pressure: 0))
        case (true, true) where prev.id != contact.id:
            emit(MoonlightTouchEmission(event: MoonlightTouchEvent.up, pointerId: UInt32(prev.id), x: prevX, y: prevY, pressure: 0))
            emit(MoonlightTouchEmission(event: MoonlightTouchEvent.down, pointerId: UInt32(contact.id), x: nextX, y: nextY, pressure: 1))
        case (true, true) where prev.x != contact.x || prev.y != contact.y:
            emit(MoonlightTouchEmission(event: MoonlightTouchEvent.move, pointerId: UInt32(contact.id), x: nextX, y: nextY, pressure: 1))
        case (true, true), (false, false):
            break
        }
    }

    private static func packFinger(_ finger: TouchpadFinger) -> Int64 {
        let activeBit: Int64 = finger.active ? 1 : 0
        let idBits = Int64(finger.id) << 1
        let xBits = Int64(UInt16(bitPattern: finger.x)) << 16
        let yBits = Int64(UInt16(bitPattern: finger.y)) << 32
        return activeBit | idBits | xBits | yBits
    }

    private static func unpackFinger(_ word: Int64) -> TouchpadFinger {
        TouchpadFinger(
            active: (word & 1) != 0,
            id: UInt8(truncatingIfNeeded: word >> 1),
            x: Int16(bitPattern: UInt16(truncatingIfNeeded: word >> 16)),
            y: Int16(bitPattern: UInt16(truncatingIfNeeded: word >> 32))
        )
    }

    private static func makeFrame(
        number: UInt8,
        activeMask: UInt16,
        report: GamepadReport,
        clickHeld: Bool
    ) -> MoonlightInput.PadFrame {
        MoonlightInput.PadFrame(
            controller: number,
            activeMask: activeMask,
            buttons: MoonlightPadTable.buttons(report, clickHeld: clickHeld),
            leftTrigger: report.lt,
            rightTrigger: report.rt,
            leftX: report.lx,
            leftY: report.ly,
            rightX: report.rx,
            rightY: report.ry
        )
    }
}
