// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
@testable import DishEngine

/// A rep's tracked lock counts in a `LOCK_STATS` build; empty in a plain build.
struct BenchRepLocks: Equatable, Sendable {
    var rows: [BenchLockRow] = []
    var nesting: [BenchPairRow] = []
    var blocking: [BenchPairRow] = []
}

#if LOCK_STATS
let benchLockStatsBuild = true
#else
let benchLockStatsBuild = false
#endif

func benchResetLockCounts() {
    #if LOCK_STATS
    resetLockStats()
    #endif
}

func benchCountedLocks() -> BenchRepLocks {
    #if LOCK_STATS
    let snapshot = lockStatsSnapshot()
    return BenchRepLocks(
        rows: benchLockRows(snapshot),
        nesting: benchPairRows(snapshot.edges),
        blocking: benchPairRows(snapshot.blocking)
    )
    #else
    return BenchRepLocks()
    #endif
}

#if LOCK_STATS
private func benchLockRows(_ snapshot: LockStatsSnapshot) -> [BenchLockRow] {
    let rows = snapshot.locks.flatMap { lock, roles in
        roles.filter { $0.value.acquisitions > 0 }.map { role, counts in
            let avgWaitNs = counts.acquisitions > 0 ? counts.waitTotalNs / counts.acquisitions : 0
            let avgHoldNs = counts.acquisitions > 0 ? counts.holdTotalNs / counts.acquisitions : 0
            return BenchLockRow(
                lock: lock,
                role: role.name,
                acquisitions: counts.acquisitions,
                contended: counts.contended,
                waitAvgUs: benchMicroseconds(avgWaitNs),
                waitMaxUs: benchMicroseconds(counts.waitMaxNs),
                holdAvgUs: benchMicroseconds(avgHoldNs),
                holdMaxUs: benchMicroseconds(counts.holdMaxNs)
            )
        }
    }
    return rows.sorted { ($0.lock, $0.role) < ($1.lock, $1.role) }
}

private func benchPairRows(_ pairs: [LockPair: UInt64]) -> [BenchPairRow] {
    pairs
        .map { BenchPairRow(first: $0.key.first, second: $0.key.second, count: $0.value) }
        .sorted { ($0.first, $0.second) < ($1.first, $1.second) }
}
#endif
