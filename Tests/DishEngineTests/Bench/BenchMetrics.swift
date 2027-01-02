// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The nearest-rank percentile of `sorted`, which is ascending: the smallest
/// sample with at least `fraction` of the samples at or below it. Nil for no
/// samples.
func benchNearestRankPercentile(_ sorted: [UInt64], _ fraction: Double) -> UInt64? {
    guard !sorted.isEmpty else { return nil }
    let rank = Int(rankFor(fraction, of: sorted.count))
    let clamped = min(max(rank, 1), sorted.count)
    return sorted[clamped - 1]
}

/// The rank a fraction of `count` samples reaches, rounded up; the nudge
/// keeps 0.999 of 1000 at 999 when the product lands a rounding error above.
private func rankFor(_ fraction: Double, of count: Int) -> Double {
    let exact = fraction * Double(count)
    return max((exact - 1e-9).rounded(.up), 0)
}

/// The index of the median of `figures`, the lower middle of an even count,
/// ties going to the earlier index; nil for no figures.
func benchMedianIndex(_ figures: [Double]) -> Int? {
    guard !figures.isEmpty else { return nil }
    let order = figures.indices.sorted { (figures[$0], $0) < (figures[$1], $1) }
    return order[(order.count - 1) / 2]
}

/// The deadlines of a stream paced to absolute times: frame `k` is due `k`
/// periods after the start, whatever happened to frame `k - 1`, so a late
/// frame never pushes the ones after it.
struct BenchPaceSchedule: Equatable, Sendable {
    static let nsPerSecond: UInt64 = 1_000_000_000

    let startNs: UInt64
    let rateHz: UInt64

    init(startNs: UInt64, rateHz: UInt64) {
        precondition(rateHz > 0, "a paced stream has a rate")
        self.startNs = startNs
        self.rateHz = rateHz
    }

    func deadline(_ frame: UInt64) -> UInt64 {
        startNs + frame * Self.nsPerSecond / rateHz
    }

    /// The frames due in the first `durationNs` after the start.
    func frames(within durationNs: UInt64) -> UInt64 {
        durationNs * rateHz / Self.nsPerSecond
    }
}

/// How long to sleep before spinning out the rest of the wait for
/// `deadlineNs`: until `spinNs` before it, or nil once inside that window.
func benchSleepBeforeSpin(nowNs: UInt64, deadlineNs: UInt64, spinNs: UInt64) -> UInt64? {
    let spinFrom = deadlineNs > spinNs ? deadlineNs - spinNs : 0
    guard spinFrom > nowNs else { return nil }
    return spinFrom - nowNs
}

/// How a producer kept its deadlines: the frames it stamped before theirs,
/// which means the pacer was not applied, and its median lateness.
struct BenchPacingCheck: Equatable, Sendable {
    static let lateLimitNs: UInt64 = 1_000_000

    let early: Int
    let medianLateNs: UInt64

    init(stampsNs: [UInt64], schedule: BenchPaceSchedule) {
        var early = 0
        var lateness: [UInt64] = []
        lateness.reserveCapacity(stampsNs.count)
        for (frame, stamp) in stampsNs.enumerated() {
            let due = schedule.deadline(UInt64(frame))
            if stamp < due {
                early += 1
            }
            lateness.append(stamp > due ? stamp - due : 0)
        }
        lateness.sort()
        self.early = early
        medianLateNs = benchNearestRankPercentile(lateness, 0.5) ?? 0
    }

    /// No frame early and the median within a millisecond of its deadline.
    var kept: Bool {
        early == 0 && medianLateNs <= Self.lateLimitNs
    }
}

/// One frame of a stream as it arrived: the 16-bit sequence it carried and
/// when it arrived.
struct BenchStreamArrival: Equatable, Sendable {
    let sequence: UInt16
    let ns: UInt64
}

/// The frame index a 16-bit sequence names: the index with those low 16 bits
/// nearest `expected`, so a stream longer than 65,536 frames resolves as long
/// as no frame arrives 32,768 frames out of place.
func benchUnwrapSequence(_ sequence: UInt16, near expected: Int) -> Int {
    let offset = Int16(bitPattern: sequence &- UInt16(truncatingIfNeeded: expected))
    return expected + Int(offset)
}

/// A stream's latency figures: each arrival matched, through its sequence, to
/// the send stamp of the frame it carried; the sequence ring is unwrapped
/// against the frame the previous arrival resolved to.
struct BenchStreamLatency: Equatable, Sendable {
    static let overLimitNs: UInt64 = 1_000_000

    let frames: Int
    let received: Int
    let duplicates: Int
    let p50Ns: UInt64
    let p95Ns: UInt64
    let p99Ns: UInt64
    let p999Ns: UInt64
    let maxNs: UInt64
    let overLimit: Int
    let longestGapNs: UInt64

    init(sentNs: [UInt64], arrivals: [BenchStreamArrival]) {
        let matched = MatchedBenchArrivals(sentNs: sentNs, arrivals: arrivals)
        let sorted = matched.latencies.sorted()
        frames = sentNs.count
        received = sorted.count
        duplicates = matched.duplicates
        p50Ns = benchNearestRankPercentile(sorted, 0.5) ?? 0
        p95Ns = benchNearestRankPercentile(sorted, 0.95) ?? 0
        p99Ns = benchNearestRankPercentile(sorted, 0.99) ?? 0
        p999Ns = benchNearestRankPercentile(sorted, 0.999) ?? 0
        maxNs = sorted.last ?? 0
        overLimit = sorted.count - (sorted.firstIndex { $0 > Self.overLimitNs } ?? sorted.count)
        longestGapNs = matched.longestGapNs
    }

    /// Frames sent that never arrived.
    var drops: Int {
        frames - received
    }
}

/// The arrivals resolved to frames: one latency per frame that arrived, the
/// repeats of a frame already seen, and the longest wait between arrivals.
private struct MatchedBenchArrivals {
    private(set) var latencies: [UInt64] = []
    private(set) var duplicates = 0
    private(set) var longestGapNs: UInt64 = 0

    init(sentNs: [UInt64], arrivals: [BenchStreamArrival]) {
        var seen = [Bool](repeating: false, count: sentNs.count)
        var expected = 0
        var previousNs: UInt64?
        latencies.reserveCapacity(arrivals.count)
        for arrival in arrivals {
            if let previousNs {
                longestGapNs = max(longestGapNs, arrival.ns &- previousNs)
            }
            previousNs = arrival.ns
            let index = benchUnwrapSequence(arrival.sequence, near: expected)
            guard sentNs.indices.contains(index) else { continue }
            expected = index + 1
            if seen[index] {
                duplicates += 1
                continue
            }
            seen[index] = true
            latencies.append(arrival.ns > sentNs[index] ? arrival.ns - sentNs[index] : 0)
        }
    }
}
