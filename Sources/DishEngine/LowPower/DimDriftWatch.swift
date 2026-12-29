// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Current burn-in-safe OLED dim position and wake-hint visibility (D-73).
/// Driven off the main-actor ticker in `DishEngine` so `DimCover` reads only
/// immutable values with zero timers or clocks (ViewPurityTests V1/V3).
package struct DimDriftFact: Equatable {
    package let step: Int
    package let offsetX: Double
    package let offsetY: Double
    package let wakeHintOpacity: Double

    package static let initial = DimDriftFact(step: 0, offsetX: 0, offsetY: 0, wakeHintOpacity: 1.0)

    package init(step: Int, offsetX: Double, offsetY: Double, wakeHintOpacity: Double) {
        self.step = step
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.wakeHintOpacity = wakeHintOpacity
    }

    package static func at(step: Int) -> DimDriftFact {
        let offset = OledDrift.normalizedOffset(step: step)
        let elapsedMs = step * OledDrift.stepIntervalMs
        return DimDriftFact(
            step: step,
            offsetX: offset.x,
            offsetY: offset.y,
            wakeHintOpacity: OledDrift.wakeHintOpacity(elapsedMs: elapsedMs)
        )
    }
}

/// Steps Halton(2, 3) drift every 2000 ms while OLED dim is active and fades
/// the wake hint out completely after 10 seconds (D-73).
@MainActor
package final class DimDriftWatch {
    private let ticker: any Ticker
    private let source = StateSource<DimDriftFact>(initial: .initial)
    private var step = 0
    private var running = false

    package init(ticker: any Ticker) {
        self.ticker = ticker
    }

    package var state: DimDriftFact {
        source.state
    }

    package func start() {
        guard !running else { return }
        running = true
        step = 0
        source.setState(.initial)
        ticker.start(every: OledDrift.stepIntervalSeconds) { [weak self] in
            self?.tick()
        }
    }

    package func stop() {
        guard running else { return }
        ticker.stop()
        running = false
        step = 0
        source.setState(.initial)
    }

    private func tick() {
        step += 1
        source.setState(.at(step: step))
    }
}
