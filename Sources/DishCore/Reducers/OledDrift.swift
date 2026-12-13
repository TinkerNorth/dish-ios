// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Burn-in-safe OLED dim drift and wake-hint timing (D-73):
/// - Halton(2, 3) low-discrepancy sequence stepped every 2000 ms distributes
///   pixel duty evenly across the safe area without repeating scanlines.
/// - Wake hint fades completely to 0 opacity after 10 seconds.
public enum OledDrift {
    public static let stepIntervalSeconds: TimeInterval = 2.0
    public static let stepIntervalMs = 2000
    public static let wakeHintFadeDurationMs = 10000

    /// Van der Corput radical inverse in `base` for 1-based `index`, in `[0, 1)`.
    public static func halton(index: Int, base: Int) -> Double {
        guard index > 0, base >= 2 else { return 0 }
        var fraction = 1.0
        var result = 0.0
        var current = index
        while current > 0 {
            fraction /= Double(base)
            result += fraction * Double(current % base)
            current /= base
        }
        return result
    }

    /// Normalized drift position in `[-1, 1]` on both axes from Halton(2, 3),
    /// centered at `(0, 0)` on step 0 before the first 2000 ms tick.
    public static func normalizedOffset(step: Int) -> (x: Double, y: Double) {
        guard step > 0 else { return (0, 0) }
        let x = halton(index: step, base: 2) * 2.0 - 1.0
        let y = halton(index: step, base: 3) * 2.0 - 1.0
        return (x, y)
    }

    /// Wake hint opacity after `elapsedMs` on the dimmed screen: visible at
    /// `1.0` initially and faded completely to `0.0` once `10 s` have elapsed.
    public static func wakeHintOpacity(elapsedMs: Int) -> Double {
        guard elapsedMs < wakeHintFadeDurationMs else { return 0 }
        let fadeStartMs = 8000
        guard elapsedMs > fadeStartMs else { return 1 }
        let progress = Double(elapsedMs - fadeStartMs) / Double(wakeHintFadeDurationMs - fadeStartMs)
        return max(0, min(1, 1.0 - progress))
    }
}
