// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Observation

/// Narrow observable holder for 1 Hz per-host latency telemetry so structural
/// connection state, cards, tabs, scene observers, and 120 Hz play surfaces
/// never invalidate when heartbeat RTT fluctuates.
@MainActor
@Observable
package final class ConnectionTelemetry {
    /// Median one-way latency in milliseconds (rounded to 0.1 ms), nil until measured.
    package private(set) var latencyOneWayMs: Double?

    package init() {}

    func update(_ value: Double?) {
        if value != latencyOneWayMs {
            latencyOneWayMs = value
        }
    }

    func reset() {
        if latencyOneWayMs != nil {
            latencyOneWayMs = nil
        }
    }
}
