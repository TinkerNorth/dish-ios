// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// One pad's reports in one rep, from their publish to the loopback peer's decrypt.
struct BenchStreamResult: Codable, Equatable, Sendable {
    let pad: String
    let source: String
    let rateHz: Int
    let frames: Int
    let received: Int
    let p50Us: Double
    let p95Us: Double
    let p99Us: Double
    let p999Us: Double
    let maxUs: Double
    let overOneMs: Int
    let longestGapMs: Double
    /// Every uplink datagram naming the pad, over the reports it was fed.
    let datagramsPerReport: Double
    let drops: Int
}

/// How one pacer kept its deadlines.
struct BenchPacingResult: Codable, Equatable, Sendable {
    let stream: String
    let rateHz: Int
    let frames: Int
    let early: Int
    let medianLateUs: Double
    let kept: Bool
    let timeConstrained: Bool
}

/// Commands the peer sent and what the return paths asked of the pads.
struct BenchFeedbackResult: Codable, Equatable, Sendable {
    let rumbleSent: Int
    let lightbarSent: Int
    let rumbleApplied: Int
    let lightbarApplied: Int
}

/// One tracked lock on one thread role, in a `LOCK_STATS` build.
struct BenchLockRow: Codable, Equatable, Sendable {
    let lock: String
    let role: String
    let acquisitions: UInt64
    let contended: UInt64
    let waitAvgUs: Double
    let waitMaxUs: Double
    let holdAvgUs: Double
    let holdMaxUs: Double
}

/// A nesting edge (outer, inner) or a blocking call and a lock held across it.
struct BenchPairRow: Codable, Equatable, Sendable {
    let first: String
    let second: String
    let count: UInt64
}

/// One rep of one scenario.
struct BenchRepResult: Codable, Equatable, Sendable {
    let streams: [BenchStreamResult]
    let pacing: [BenchPacingResult]
    let feedback: BenchFeedbackResult?
    /// Routing-table refreshes the main actor ran, and the tally it last read.
    let refreshes: Int
    let talliedReports: UInt64
    let locks: [BenchLockRow]
    let nesting: [BenchPairRow]
    let blocking: [BenchPairRow]
}

struct BenchScenarioResult: Codable, Equatable, Sendable {
    let name: String
    let summary: String
    /// The rep whose pad A p99.9 is the median.
    let reportedRep: Int
    let reps: [BenchRepResult]

    var reported: BenchRepResult? {
        reps.indices.contains(reportedRep) ? reps[reportedRep] : nil
    }
}

struct BenchSettings: Codable, Equatable, Sendable {
    let rateHz: Int
    let secs: Double
    let reps: Int
    let smoke: Bool
    let lockStats: Bool
    /// How long before each deadline a pacer stops waiting and spins, from
    /// how late a time-constrained 2 ms wait woke at the 90th percentile.
    let spinUs: Double
    let timerLateP90Us: Double
    let timeConstrained: Bool
    let scenarios: [String]
}

/// One bench invocation: what `DISH_BENCH_OUT` writes and both the report
/// builder and `scripts/measurements-compare.py` read.
struct BenchRecord: Codable, Equatable, Sendable {
    static let currentSchema = 1

    let schema: Int
    let settings: BenchSettings
    let machine: BenchMachineInfo
    let scenarios: [BenchScenarioResult]
}

extension BenchStreamResult {
    init(_ summary: BenchStreamLatency, pad: String, source: String, rateHz: Int, datagrams: Int) {
        self.init(
            pad: pad,
            source: source,
            rateHz: rateHz,
            frames: summary.frames,
            received: summary.received,
            p50Us: benchMicroseconds(summary.p50Ns),
            p95Us: benchMicroseconds(summary.p95Ns),
            p99Us: benchMicroseconds(summary.p99Ns),
            p999Us: benchMicroseconds(summary.p999Ns),
            maxUs: benchMicroseconds(summary.maxNs),
            overOneMs: summary.overLimit,
            longestGapMs: benchMicroseconds(summary.longestGapNs) / 1000,
            datagramsPerReport: summary.frames > 0 ? Double(datagrams) / Double(summary.frames) : 0,
            drops: summary.drops
        )
    }
}

extension BenchPacingResult {
    init(_ check: BenchPacingCheck, stream: String, rateHz: Int, frames: Int, timeConstrained: Bool) {
        self.init(
            stream: stream,
            rateHz: rateHz,
            frames: frames,
            early: check.early,
            medianLateUs: benchMicroseconds(check.medianLateNs),
            kept: check.kept,
            timeConstrained: timeConstrained
        )
    }
}
