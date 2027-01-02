// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// True as soon as `condition` holds, false when it still does not after `timeout` seconds.
/// Asks on the caller's actor. The default is generous because only a failing test reaches it;
/// a test asserting that something does not happen passes its own shorter timeout.
public nonisolated(nonsending) func waitUntil(
    timeout: TimeInterval = 10,
    _ condition: () -> Bool
) async -> Bool {
    let start = ContinuousClock.now
    while !condition() {
        guard ContinuousClock.now - start < .seconds(timeout) else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

/// Synchronous run-loop wait for non-async tests that pump a specific run-loop mode
/// (default `.default`, or `.tracking` when proving timers fire during scroll).
public func waitUntilOnRunLoop(
    timeout: TimeInterval = 2,
    mode: RunLoop.Mode = .default,
    _ condition: () -> Bool
) -> Bool {
    let start = ContinuousClock.now
    while !condition() {
        guard ContinuousClock.now - start < .seconds(timeout) else { return false }
        _ = RunLoop.current.run(mode: mode, before: Date().addingTimeInterval(0.01))
    }
    return true
}
