// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Stress tests proving the lent-touchpad race and `PadRecord` seqlock split
/// are thread-safe under concurrent input reports, motion samples, lent phone
/// touchpad samples, rapid main-thread route swaps, and concurrent diagnostics reads.
final class PadFeedConcurrencyTests: XCTestCase {

    func testConcurrentInputLentTouchpadRouteSwapsAndRecordReadsNeverCorrupt() {
        let sinkA = CountingPadSink()
        let sinkB = CountingPadSink()
        let feed = PadFeed(deviceId: "pad-0", lastInputMs: AtomicInt(0), sent: AtomicCounter())
        let record = feed.record
        let flags = ForwardingFlags(motion: true, touchpad: true)
        feed.post(route: Route(sink: sinkA, slot: SlotIndex(0), flags: flags))

        let group = DispatchGroup()
        let tornDetected = AtomicBool(false)
        let consistentReads = AtomicCounter()
        spawnInputLane(feed: feed, iterations: 15000, group: group)
        spawnTouchpadLane(feed: feed, iterations: 15000, group: group)
        spawnLentTouchpadLane(feed: feed, iterations: 15000, group: group)
        spawnRouteSwapLane(feed: feed, sinkA: sinkA, sinkB: sinkB, flags: flags, group: group)
        spawnReaderLane(record: record, consistentReads: consistentReads, tornDetected: tornDetected, group: group)

        XCTAssertEqual(group.wait(timeout: .now() + 30), .success)
        XCTAssertFalse(tornDetected.get(), "PadRecord split seqlocks must never yield torn report, motion, or touch snapshots")
        XCTAssertEqual(consistentReads.current(), 10000)
        XCTAssertGreaterThan(sinkA.reports.current() + sinkB.reports.current(), 0)
        XCTAssertGreaterThanOrEqual(record.touchCount, 30000, "both hardware and lent touchpad writes must be counted without lost updates")
        XCTAssertGreaterThan(sinkA.touches.current() + sinkB.touches.current(), 0)
    }

    private func spawnInputLane(feed: PadFeed, iterations: Int, group: DispatchGroup) {
        group.enter()
        Thread {
            for idx in 0 ..< iterations {
                let val = Int16(truncatingIfNeeded: idx)
                feed.publishIfChanged(GamepadReport(buttons: UInt16(truncatingIfNeeded: idx), lx: val, ly: val))
                if (idx & 3) == 0 {
                    feed.publishMotion(MotionSample(gyroX: val, gyroY: val, gyroZ: val, accelX: 0, accelY: 0, accelZ: 8192))
                }
            }
            group.leave()
        }.start()
    }

    private func spawnTouchpadLane(feed: PadFeed, iterations: Int, group: DispatchGroup) {
        group.enter()
        Thread {
            for idx in 0 ..< iterations {
                let coord = Int16(truncatingIfNeeded: idx % 1000)
                let finger = TouchpadFinger(active: true, id: 1, x: coord, y: coord)
                feed.publishTouchpad(TouchpadSample(finger0: finger, finger1: .none, buttonPressed: (idx & 1) == 0))
            }
            group.leave()
        }.start()
    }

    private func spawnLentTouchpadLane(feed: PadFeed, iterations: Int, group: DispatchGroup) {
        group.enter()
        Thread {
            for idx in 0 ..< iterations {
                let coord = Int16(truncatingIfNeeded: -(idx % 1000))
                let finger = TouchpadFinger(active: true, id: 2, x: coord, y: coord)
                feed.publishLentTouchpad(TouchpadSample(finger0: finger, finger1: .none, buttonPressed: (idx & 1) != 0))
            }
            group.leave()
        }.start()
    }

    private func spawnRouteSwapLane(
        feed: PadFeed,
        sinkA: CountingPadSink,
        sinkB: CountingPadSink,
        flags: ForwardingFlags,
        group: DispatchGroup
    ) {
        group.enter()
        Thread {
            for idx in 0 ..< 2000 {
                let sink = (idx & 1) == 0 ? sinkA : sinkB
                feed.post(route: Route(sink: sink, slot: SlotIndex(idx & 3), flags: flags))
            }
            group.leave()
        }.start()
    }

    private func spawnReaderLane(
        record: PadRecord,
        consistentReads: AtomicCounter,
        tornDetected: AtomicBool,
        group: DispatchGroup
    ) {
        group.enter()
        Thread {
            for _ in 0 ..< 10000 {
                if let snap = record.read() {
                    if let report = snap.raw, report.lx != report.ly {
                        tornDetected.set(true)
                    }
                    if let motion = snap.motion, motion.gyroX != motion.gyroY || motion.gyroY != motion.gyroZ {
                        tornDetected.set(true)
                    }
                    if let touch = snap.touch, touch.finger0.x != touch.finger0.y {
                        tornDetected.set(true)
                    }
                }
                consistentReads.increment()
            }
            group.leave()
        }.start()
    }
}

private final class CountingPadSink: PadSink, Sendable {
    let reports = AtomicCounter()
    let motions = AtomicCounter()
    let touches = AtomicCounter()

    func send(_: GamepadReport, slot _: SlotIndex) {
        reports.increment()
    }

    func send(_: MotionSample, timestampDeltaUs _: UInt32, slot _: SlotIndex) {
        motions.increment()
    }

    func send(_: TouchpadSample, eventTimeMs _: UInt32, slot _: SlotIndex) {
        touches.increment()
    }

    func send(battery _: BatteryReading, slot _: SlotIndex) {}
}
