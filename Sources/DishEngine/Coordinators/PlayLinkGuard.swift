// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// How long a transient link drop waits before raising the play-screen
/// link-loss guard overlay (5 s disconnect grace).
let playDisconnectGraceSeconds: TimeInterval = 5.0

/// Runs `reducePlayLinkGuard` on a ticker: it keeps the guard's state, times
/// the grace and publishes whether the link is lost.
@MainActor
final class PlayLinkGuard {
    let lost = StateSource<Bool>(initial: false)

    private let ticker: any Ticker
    private var state = PlayLinkGuardState.idle

    init(ticker: any Ticker) {
        self.ticker = ticker
    }

    /// `linkUp` answers for the PC play is open on, now and again when the
    /// grace runs out: nil when play is open on none.
    func evaluate(linkUp: @escaping @MainActor () -> Bool?) {
        apply(.evaluated(linkUp: linkUp()), linkUp: linkUp)
    }

    func cancel() {
        apply(.cancelled, linkUp: { nil })
    }

    private func apply(_ event: PlayLinkGuardEvent, linkUp: @escaping @MainActor () -> Bool?) {
        let step = reducePlayLinkGuard(state, event)
        state = step.state
        switch step.effect {
        case .none:
            break
        case .startGrace:
            ticker.start(every: playDisconnectGraceSeconds) { [weak self] in
                self?.apply(.graceElapsed(linkUp: linkUp()), linkUp: linkUp)
            }
        case .stopGrace:
            ticker.stop()
        }
        lost.setState(state == .lost)
    }
}
