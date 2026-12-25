// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Pure state machine for decoder load (`BEHIND`, `decode10us`, and the 2 s
/// stall timeout) specified in `satellite/docs/contract.md`, "A viewer that is
/// behind" and Rule 7.
package struct DecoderLoad: Equatable, Sendable {
    package static let behindTimeoutUs: UInt64 = 100_000
    package static let decodeSampleWindowUs: UInt64 = 2_000_000
    package static let stallTimeoutUs: UInt64 = 2_000_000
    private static let maxDecodeSamples = 4

    private struct DecodeSample: Equatable, Sendable {
        let recordedAtUs: UInt64
        let durationUs: UInt64
    }

    package private(set) var inFlight = 0
    package private(set) var isBehind = false

    /// Smallest number of frames truly observed in the decoder right after a
    /// picture left; preserved across a 100 ms `BEHIND` timeout guess.
    private var minObservedBaseline: Int?
    /// Temporary baseline guess taken when `BEHIND` hits 100 ms without output.
    private var guessedBaseline: Int?
    private var behindSinceUs: UInt64?
    private var prevLeaveUs: UInt64?
    private var prevLeaveHadWaiting = false
    private var submittedSinceLastLeave = false
    private var stallClockStartUs: UInt64?
    private var samples: [DecodeSample] = []

    package init() {}

    /// Active steady-state baseline: the temporary 100 ms guess when active,
    /// otherwise the smallest observed `inFlight` right after a picture left;
    /// nil before the first picture leaves.
    package var baseline: Int? {
        guessedBaseline ?? minObservedBaseline
    }

    /// True while `baseline` reflects an unconfirmed 100 ms timeout guess.
    package var baselineIsGuess: Bool {
        guessedBaseline != nil
    }

    /// Frames currently waiting beyond the decoder's steady-state baseline.
    package var waitingFrames: Int {
        guard let baseline else { return 0 }
        return max(0, inFlight - baseline)
    }

    /// Resets all decoder load state after starting or restarting the decoder.
    package mutating func reset() {
        inFlight = 0
        minObservedBaseline = nil
        guessedBaseline = nil
        isBehind = false
        behindSinceUs = nil
        prevLeaveUs = nil
        prevLeaveHadWaiting = false
        submittedSinceLastLeave = false
        stallClockStartUs = nil
        samples.removeAll(keepingCapacity: true)
    }

    /// Called when one frame is submitted to the decoder.
    /// Returns true if `isBehind` changed.
    @discardableResult
    package mutating func frameSubmitted(at nowUs: UInt64) -> Bool {
        if inFlight == 0 || stallClockStartUs == nil {
            stallClockStartUs = nowUs
        }
        inFlight += 1
        submittedSinceLastLeave = true
        let wasBehind = isBehind
        if !isBehind, waitingFrames >= 4 {
            isBehind = true
            behindSinceUs = nowUs
        }
        return isBehind != wasBehind
    }

    /// Called when one picture leaves the decoder.
    /// Returns true if `isBehind` changed.
    @discardableResult
    package mutating func pictureLeft(at nowUs: UInt64) -> Bool {
        if inFlight > 0 {
            inFlight -= 1
        }
        let wasWaitingAtPrevLeave = prevLeaveHadWaiting
        if let prev = prevLeaveUs, wasWaitingAtPrevLeave, nowUs >= prev {
            recordDecodeSample(durationUs: nowUs - prev, nowUs: nowUs)
        }
        updateBaselineOnLeave()
        let waitingNow = waitingFrames
        let wasBehind = isBehind
        if waitingNow >= 2 {
            isBehind = true
            behindSinceUs = nowUs
        } else if waitingNow <= 1 {
            isBehind = false
            behindSinceUs = nil
        }
        prevLeaveUs = nowUs
        prevLeaveHadWaiting = waitingNow > 0
        submittedSinceLastLeave = false
        stallClockStartUs = inFlight > 0 ? nowUs : nil
        return isBehind != wasBehind
    }

    /// Advances the 100 ms behind-without-output cap. Returns true if `isBehind` cleared.
    @discardableResult
    package mutating func tick(nowUs: UInt64) -> Bool {
        guard isBehind, let since = behindSinceUs, nowUs >= since + Self.behindTimeoutUs else {
            return false
        }
        guessedBaseline = inFlight
        submittedSinceLastLeave = false
        isBehind = false
        behindSinceUs = nil
        return true
    }

    /// Rule 7: true when a frame was given and no picture left for 2 s since
    /// the first frame given after the last picture left (or decoder start).
    package func isStalled(nowUs: UInt64) -> Bool {
        guard inFlight > 0, let start = stallClockStartUs else { return false }
        return nowUs >= start + Self.stallTimeoutUs
    }

    /// Mean of up to the last 4 per-picture decode durations within the last 2 s,
    /// expressed in units of 10 µs (0 when none, saturating at 65,535).
    package mutating func decode10us(nowUs: UInt64) -> UInt16 {
        pruneSamples(nowUs: nowUs)
        guard !samples.isEmpty else { return 0 }
        let total = samples.reduce(UInt64(0)) { $0 + $1.durationUs }
        let meanUs = total / UInt64(samples.count)
        return saturateU16(meanUs / 10)
    }

    private mutating func updateBaselineOnLeave() {
        if let guess = guessedBaseline {
            if !submittedSinceLastLeave || inFlight < guess {
                guessedBaseline = nil
                recordObservedBaseline(inFlight)
            }
            return
        }
        recordObservedBaseline(inFlight)
    }

    private mutating func recordObservedBaseline(_ value: Int) {
        if let prev = minObservedBaseline {
            minObservedBaseline = min(prev, value)
        } else {
            minObservedBaseline = value
        }
    }

    private mutating func recordDecodeSample(durationUs: UInt64, nowUs: UInt64) {
        pruneSamples(nowUs: nowUs)
        samples.append(DecodeSample(recordedAtUs: nowUs, durationUs: durationUs))
        if samples.count > Self.maxDecodeSamples {
            samples.removeFirst()
        }
    }

    private mutating func pruneSamples(nowUs: UInt64) {
        let cutoff = nowUs >= Self.decodeSampleWindowUs ? (nowUs - Self.decodeSampleWindowUs) : 0
        samples.removeAll { $0.recordedAtUs < cutoff }
    }
}
