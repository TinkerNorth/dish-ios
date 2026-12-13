// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// How a satellite's controller indices are handed out. Satellite carries up
/// to `maxControllers` pads (up to 16; Moonlight caps at 4); each bound pad
/// holds the lowest index free when it bound, and keeps it until it lets go.
public enum SatelliteSlots {
    public static let maxPerSatellite = ProtocolConstants.maxControllersPerConnection
    public static let maxPerMoonlight = 4

    /// The lowest index no bound pad holds within `[0, capacity)`, or nil when full.
    public static func lowestFreeIndex(taken: Set<Int>, maxSlots: Int = maxPerSatellite) -> Int? {
        let limit = min(max(maxSlots, 0), maxPerSatellite)
        return (0 ..< limit).first { !taken.contains($0) }
    }

    /// Privacy-isolated count of slots held by other clients, derived strictly
    /// from `HeartbeatAck`: `max(0, totalActiveControllers - popcount(activeBitmap))`.
    public static func elsewhereSlots(totalActive: UInt8, activeBitmap: UInt16) -> Int {
        max(0, Int(totalActive) - activeBitmap.nonzeroBitCount)
    }
}
