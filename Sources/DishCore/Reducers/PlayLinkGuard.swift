// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The play screen's link-lost guard: a drop starts one grace, a later look
// at the link leaves that grace running, the link coming back or play
// ending cancels it, and a PC still away when the grace runs out is lost.

import Foundation

public enum PlayLinkGuardState: Equatable, Sendable, CaseIterable {
    case idle
    /// The link is down and the grace is running.
    case grace
    /// The grace ran out with the link still down: the guard is up.
    case lost
}

/// `linkUp` is the link of the PC play is open on; nil when play is open on none.
public enum PlayLinkGuardEvent: Equatable, Sendable {
    case evaluated(linkUp: Bool?)
    case graceElapsed(linkUp: Bool?)
    case cancelled
}

public enum PlayLinkGuardEffect: Equatable, Sendable {
    case none
    case startGrace
    case stopGrace
}

public func reducePlayLinkGuard(
    _ state: PlayLinkGuardState,
    _ event: PlayLinkGuardEvent
) -> (state: PlayLinkGuardState, effect: PlayLinkGuardEffect) {
    switch event {
    case .evaluated(linkUp: false):
        state == .idle ? (.grace, .startGrace) : (state, .none)
    case .evaluated, .cancelled:
        (.idle, .stopGrace)
    case let .graceElapsed(linkUp):
        switch state {
        case .grace: (linkUp == false ? .lost : .idle, .stopGrace)
        case .idle, .lost: (state, .stopGrace)
        }
    }
}
