// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// 10-second sliding-window minimum for the media lane's late-datagram detector
/// (`satellite/docs/contract.md`, "A path that is behind").
/// Uses a bounded circular ring buffer so monotonic deque pushes and evictions
/// run in O(1) amortized time with bounded memory.
package struct WindowedMinimum: Equatable, Sendable {
    package static let windowUs: UInt64 = 10_000_000
    package static let minLateThresholdUs: UInt64 = 10000
    package static let maxSamples = 4096

    private struct Sample: Equatable, Sendable {
        let arrivalUs: UInt64
        let deltaUs: Int64
    }

    private struct SampleRing: Equatable, Sendable {
        private var storage: [Sample] = []
        private var head = 0
        private(set) var length = 0

        var isEmpty: Bool {
            length == 0
        }

        var first: Sample? {
            isEmpty ? nil : storage[head]
        }

        var last: Sample? {
            isEmpty ? nil : storage[(head + length - 1) & (storage.count - 1)]
        }

        mutating func popFirst() {
            guard !isEmpty else { return }
            head = (head + 1) & (storage.count - 1)
            length -= 1
        }

        mutating func popLast() {
            guard !isEmpty else { return }
            length -= 1
        }

        mutating func pushLast(_ sample: Sample) {
            if storage.isEmpty {
                storage = [Sample](repeating: sample, count: 16)
                head = 0
                length = 1
                return
            }
            if length == storage.count {
                guard storage.count < WindowedMinimum.maxSamples else { return }
                grow(placeholder: sample)
            }
            let tail = (head + length) & (storage.count - 1)
            storage[tail] = sample
            length += 1
        }

        private mutating func grow(placeholder: Sample) {
            let newCapacity = min(storage.count * 2, WindowedMinimum.maxSamples)
            var next = [Sample](repeating: placeholder, count: newCapacity)
            let oldMask = storage.count - 1
            for index in 0 ..< length {
                next[index] = storage[(head + index) & oldMask]
            }
            storage = next
            head = 0
        }

        static func == (lhs: SampleRing, rhs: SampleRing) -> Bool {
            guard lhs.length == rhs.length else { return false }
            let leftMask = lhs.storage.count - 1
            let rightMask = rhs.storage.count - 1
            for index in 0 ..< lhs.length
                where lhs.storage[(lhs.head + index) & leftMask] != rhs.storage[(rhs.head + index) & rightMask]
            {
                return false
            }
            return true
        }
    }

    private var ring = SampleRing()
    private var lastRawDelta: UInt32 = 0
    private var unwrappedDelta: Int64 = 0
    private var hasSample = false

    package private(set) var pathBehind = false
    private var lastReportUs: UInt64?

    package init() {}

    /// Result of observing one datagram's arrival against its `sendTimeUs`.
    package struct Observation: Equatable, Sendable {
        package let lateUs: UInt64
        package let isLate: Bool
        package let shouldReportNow: Bool
    }

    /// Observes a datagram arriving at `arrivalUs` (client stream clock) carrying
    /// `sendTimeUs` (low 32 bits of host stream clock), evaluating whether the
    /// path is behind and whether an immediate REPORT is due.
    package mutating func observe(
        arrivalUs: UInt64,
        sendTimeUs: UInt32,
        frameIntervalUs: UInt64
    ) -> Observation {
        let delta = nextUnwrappedDelta(arrivalUs: arrivalUs, sendTimeUs: sendTimeUs)
        push(arrivalUs: arrivalUs, deltaUs: delta)
        let minimum = ring.first?.deltaUs ?? delta
        let lateUs = delta > minimum ? UInt64(delta - minimum) : 0
        let threshold = max(frameIntervalUs, Self.minLateThresholdUs)
        let isLate = lateUs > threshold
        let shouldReport = evaluateReport(isLate: isLate, arrivalUs: arrivalUs, frameIntervalUs: frameIntervalUs)
        return Observation(lateUs: lateUs, isLate: isLate, shouldReportNow: shouldReport)
    }

    /// Notes that a REPORT was just sent at `nowUs`.
    package mutating func noteReportSent(at nowUs: UInt64) {
        lastReportUs = nowUs
    }

    /// True if a completed frame should trigger a report while the path is behind.
    package var reportOnEachCompletedFrame: Bool {
        pathBehind
    }

    /// Current minimum unwrapped delta inside the 10 s window, if any.
    package var currentMinimum: Int64? {
        ring.first?.deltaUs
    }

    /// Number of samples retained in the monotonic ring (diagnostic/test helper).
    package var bufferedSampleCount: Int {
        ring.length
    }

    private mutating func nextUnwrappedDelta(arrivalUs: UInt64, sendTimeUs: UInt32) -> Int64 {
        let raw = UInt32(truncatingIfNeeded: arrivalUs) &- sendTimeUs
        if !hasSample {
            hasSample = true
            lastRawDelta = raw
            unwrappedDelta = Int64(Int32(bitPattern: raw))
            return unwrappedDelta
        }
        let step = Int32(bitPattern: raw &- lastRawDelta)
        lastRawDelta = raw
        unwrappedDelta &+= Int64(step)
        return unwrappedDelta
    }

    private mutating func push(arrivalUs: UInt64, deltaUs: Int64) {
        let cutoff = arrivalUs >= Self.windowUs ? (arrivalUs - Self.windowUs) : 0
        while let front = ring.first, front.arrivalUs < cutoff {
            ring.popFirst()
        }
        while let back = ring.last, back.deltaUs >= deltaUs {
            ring.popLast()
        }
        ring.pushLast(Sample(arrivalUs: arrivalUs, deltaUs: deltaUs))
    }

    private mutating func evaluateReport(isLate: Bool, arrivalUs: UInt64, frameIntervalUs: UInt64) -> Bool {
        if isLate {
            if !pathBehind {
                pathBehind = true
                return true
            }
            if let last = lastReportUs {
                return arrivalUs >= last + frameIntervalUs
            }
            return true
        }
        if pathBehind {
            pathBehind = false
            return true
        }
        return false
    }
}
