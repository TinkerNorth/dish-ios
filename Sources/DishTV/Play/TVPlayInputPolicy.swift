// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Action produced when the user presses Siri Remote Menu/Back during a live TV stream.
package enum TVMenuAction: Equatable, Sendable {
    /// Overlay is hidden: summon Command Overlay focused on `Leave stream`.
    case summonOverlay
    /// A sub-panel (Quick Settings drawer or Switch App strip) is open: close it first.
    case closeDrawer
    /// Command Overlay is visible: dismiss cleanly back to unobstructed live video.
    case dismissOverlay
}

/// Pure policy governing `GCEventViewController.controllerUserInteractionEnabled`
/// and Menu/Back button handling on Apple TV (`D-96`, `D-97`, `D-99`).
package enum TVPlayInputPolicy {

    /// While streaming unobstructed in Game Mode, `controllerUserInteractionEnabled`
    /// MUST be `false` so physical gamepads (B, D-pad, A) never steer tvOS Focus
    /// Engine or synthesize accidental Menu/Back presses. The instant the Command
    /// Overlay, Quick Settings drawer, Switch App strip, or a confirmation dialog
    /// opens, it flips to `true` so the same controller steers the UI cleanly.
    package static func shouldEnableControllerUserInteraction(
        overlayVisible: Bool,
        drawerOrDialogOpen: Bool,
        inputMode: SessionInputMode
    ) -> Bool {
        if overlayVisible || drawerOrDialogOpen {
            return true
        }
        // In unobstructed Desktop Mode, controllers also drive the virtual cursor
        // directly (not Focus Engine), so keep UIKit controller interaction off.
        switch inputMode {
        case .game, .desktop:
            return false
        }
    }

    /// Resolves Siri Remote Menu/Back while `TVPlayCover` is presented.
    /// Never falls through to `super` (so Menu never exits to Apple TV Home mid-stream).
    package static func menuAction(overlayVisible: Bool, drawerOrDialogOpen: Bool) -> TVMenuAction {
        if drawerOrDialogOpen {
            return .closeDrawer
        }
        return overlayVisible ? .dismissOverlay : .summonOverlay
    }
}

/// Pure zero-allocation detector for the tvOS controller chords (`D-97`, `D-99`):
/// - `LB + RB + Select + Start` rising edge → summons Command Overlay.
/// - `Hold Start 800 ms` (without the 4-button chord) → toggles Game ↔ Desktop mode.
package struct TVControllerChordMachine: Sendable {
    package struct StepResult: Equatable, Sendable {
        package let summonOverlay: Bool
        package let toggleInputMode: Bool
    }

    private var overlayChordLatched = false
    private var modeDetector = ControllerChordDetector()

    package init() {}

    package mutating func step(
        leftShoulder: Bool,
        rightShoulder: Bool,
        selectPressed: Bool,
        startPressed: Bool,
        nowMs: UInt64
    ) -> StepResult {
        let allFour = leftShoulder && rightShoulder && selectPressed && startPressed
        if allFour {
            let triggered = !overlayChordLatched
            overlayChordLatched = true
            modeDetector.reset()
            return StepResult(summonOverlay: triggered, toggleInputMode: false)
        }
        overlayChordLatched = false
        let modeStep = modeDetector.step(startPressed: startPressed, nowMs: nowMs)
        return StepResult(summonOverlay: false, toggleInputMode: modeStep.toggleModeTriggered)
    }

    package mutating func reset() {
        overlayChordLatched = false
        modeDetector.reset()
    }
}

/// Converts Siri Remote Clickpad touch-surface absolute coordinates (`-1...1`)
/// into relative PC pointer deltas (`dx`, `dy`) for Desktop Mode (`D-97`, `D-99`).
package struct TVSiriRemoteCursorTracker: Sendable {
    package static let sensitivity: Float = 520.0
    package static let deadzone: Float = 0.008

    private var previousX: Float?
    private var previousY: Float?

    package init() {}

    package mutating func update(x: Float, y: Float, touching: Bool) -> (dx: Int16, dy: Int16)? {
        guard touching else {
            reset()
            return nil
        }
        defer {
            previousX = x
            previousY = y
        }
        guard let prevX = previousX, let prevY = previousY else { return nil }
        let rawDx = x - prevX
        let rawDy = -(y - prevY)
        guard abs(rawDx) > Self.deadzone || abs(rawDy) > Self.deadzone else { return nil }
        let dx = Int16(clamping: Int((rawDx * Self.sensitivity).rounded()))
        let dy = Int16(clamping: Int((rawDy * Self.sensitivity).rounded()))
        guard dx != 0 || dy != 0 else { return nil }
        return (dx: dx, dy: dy)
    }

    package mutating func reset() {
        previousX = nil
        previousY = nil
    }
}
