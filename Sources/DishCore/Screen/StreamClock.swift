// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Tracks the offset between the host's stream clock and the client's stream
/// clock via PING/PONG exchanges (`satellite/docs/contract.md`, "Clocks").
/// Keeps the exchange with the shortest round trip.
package struct StreamClock: Equatable, Sendable {
    /// Shortest observed network round-trip time in microseconds.
    package private(set) var bestRttUs: UInt64?
    /// `clientTimeUs ≈ hostTimeUs + hostToClientOffsetUs`.
    package private(set) var hostToClientOffsetUs: Int64?

    package init() {}

    /// Incorporates one PONG reply received at `clientReceiveUs`.
    /// Returns the measured round-trip time in microseconds, or nil if invalid.
    @discardableResult
    package mutating func recordPong(_ pong: MediaPongPacket, clientReceiveUs: UInt64) -> UInt64? {
        guard clientReceiveUs >= pong.clientTimeUs else { return nil }
        let totalSpan = clientReceiveUs - pong.clientTimeUs
        let hostHold = pong.hostSendUs >= pong.hostReceiveUs ? (pong.hostSendUs - pong.hostReceiveUs) : 0
        let rtt = totalSpan >= hostHold ? (totalSpan - hostHold) : 0
        if let best = bestRttUs, rtt >= best {
            return rtt
        }
        bestRttUs = rtt
        let leg1 = Int64(bitPattern: pong.clientTimeUs) &- Int64(bitPattern: pong.hostReceiveUs)
        let leg2 = Int64(bitPattern: clientReceiveUs) &- Int64(bitPattern: pong.hostSendUs)
        hostToClientOffsetUs = (leg1 / 2) + (leg2 / 2) + ((leg1 % 2 + leg2 % 2) / 2)
        return rtt
    }

    /// Estimates end-to-end capture-to-display latency in microseconds from a
    /// frame's 32-bit `sendTimeUs`, its `captureAgeUs`, and the display time on
    /// the client's stream clock. Nil until at least one PONG established offset.
    package func captureToDisplayUs(
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        displayClientUs: UInt64
    ) -> UInt64? {
        guard let offset = hostToClientOffsetUs else { return nil }
        let estimatedHostNow = Int64(bitPattern: displayClientUs) &- offset
        let estimatedLow32 = UInt32(truncatingIfNeeded: estimatedHostNow)
        let delta = Int32(bitPattern: sendTimeUs &- estimatedLow32)
        let sendHostUs = estimatedHostNow &+ Int64(delta)
        let captureHostUs = sendHostUs &- Int64(captureAgeUs)
        let captureClientUs = captureHostUs &+ offset
        let latency = Int64(bitPattern: displayClientUs) &- captureClientUs
        return latency > 0 ? UInt64(latency) : 0
    }

    /// Modulo-2^32 signed microsecond difference `(lhs - rhs)`.
    package static func signedDelta32(_ lhs: UInt32, _ rhs: UInt32) -> Int32 {
        Int32(bitPattern: lhs &- rhs)
    }
}
