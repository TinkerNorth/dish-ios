// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Whether Dish holds the screen on: a session streaming with a binding
/// that is active (a pad iOS lists, or the on-screen controller while its
/// screen is up) and Keep screen on set. A session being brought back, one
/// that stopped responding or failed, a bare connection and a binding whose
/// pad is away let the phone lock like any other app. The low-power
/// countdown runs exactly while the screen is held.
/// Whether Dish holds the screen on (M-7 union rule, D-69): ANY live session
/// streaming with an active binding (`active > 0`) and Keep screen on set.
/// Evaluates the union across ALL live sessions so a background streaming PC
/// never lets the screen lock while another PC holds idle/remembered bindings.
package func screenHeld(sessions: [SessionFact], keepScreenOn: Bool) -> Bool {
    guard keepScreenOn else { return false }
    return sessions.contains { streams($0.phase) && $0.active > 0 }
}

/// Single-session convenience delegating to the multi-session union rule.
package func screenHeld(session: SessionFact?, keepScreenOn: Bool) -> Bool {
    screenHeld(sessions: session.map { [$0] } ?? [], keepScreenOn: keepScreenOn)
}

private func streams(_ phase: SessionPhase) -> Bool {
    switch phase {
    case .streaming: true
    case .stoppedResponding, .reconnecting, .failed: false
    }
}
