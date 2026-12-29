// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Explicit session input mode (`D-99` Desktop Mode vs Game Mode).
/// Automatically synced with host `sessionMode` and `0x0020 MSG_SESSION_MODE`
/// (`0x00 = DESKTOP`, `0x01 = GAME` matching `satellite/src/core/types.h`).
package enum SessionInputMode: UInt8, Codable, Equatable, Sendable, CaseIterable {
    case desktop = 0
    case game = 1

    package var wireName: String {
        switch self {
        case .game: "game"
        case .desktop: "desktop"
        }
    }

    package init?(wireName: String?) {
        switch wireName?.lowercased() {
        case "game": self = .game
        case "desktop": self = .desktop
        default: return nil
        }
    }

    package var toggled: SessionInputMode {
        self == .game ? .desktop : .game
    }
}

/// Touch pointer interaction style in Desktop Mode on iPhone & iPad (`D-99`).
package enum DesktopTouchStyle: String, Codable, Equatable, Sendable, CaseIterable {
    /// Relative cursor movement + two-finger scroll + pinch-zoom.
    case trackpad
    /// Direct tap-where-you-touch absolute pointer (`MSG_POINTER_ABS` / `0x00000005`).
    case directTouch
}

/// Pure, lock-free detector for the canonical `Hold Start 800 ms` Game <-> Desktop
/// mode toggle chord (`D-99`), suppressing premature Start leakage while held.
package struct ControllerChordDetector: Sendable {
    package static let holdThresholdMs: UInt64 = 800

    private var startPressedAtMs: UInt64?
    private var chordFiredForCurrentHold = false

    package init() {}

    package struct StepResult: Equatable, Sendable {
        package let toggleModeTriggered: Bool
        /// True when a short tap of Start was released before 800 ms and should
        /// be pulsed cleanly to the game.
        package let emitShortStartPulse: Bool
        /// True while the detector is suppressing raw Start press awaiting the 800 ms verdict.
        package let suppressRawStart: Bool
    }

    /// Evaluates one gamepad tick (`startPressed` + monotonic `nowMs`).
    package mutating func step(startPressed: Bool, nowMs: UInt64) -> StepResult {
        if startPressed {
            if let began = startPressedAtMs {
                if !chordFiredForCurrentHold, nowMs >= began, nowMs - began >= Self.holdThresholdMs {
                    chordFiredForCurrentHold = true
                    return StepResult(toggleModeTriggered: true, emitShortStartPulse: false, suppressRawStart: true)
                }
                return StepResult(toggleModeTriggered: false, emitShortStartPulse: false, suppressRawStart: true)
            } else {
                startPressedAtMs = nowMs
                chordFiredForCurrentHold = false
                return StepResult(toggleModeTriggered: false, emitShortStartPulse: false, suppressRawStart: true)
            }
        } else {
            defer {
                startPressedAtMs = nil
                chordFiredForCurrentHold = false
            }
            let wasHeldShort = startPressedAtMs != nil && !chordFiredForCurrentHold
            return StepResult(toggleModeTriggered: false, emitShortStartPulse: wasHeldShort, suppressRawStart: false)
        }
    }

    package mutating func reset() {
        startPressedAtMs = nil
        chordFiredForCurrentHold = false
    }
}

/// Pure, zero-allocation Controller Virtual Mouse (`D-99`) translating physical
/// gamepad inputs in Desktop Mode into relative pointer deltas, scroll notches,
/// mouse buttons, and OSK toggle:
/// - Right stick (`rx`, `ry`): cursor velocity with smooth quadratic acceleration
/// - Left stick (`lx`, `ly`): vertical + horizontal scroll
/// - `A` / `R2`: left click
/// - `B` / `L2`: right click
/// - `X`: middle click
/// - `Y`: toggle on-screen keyboard (rising edge)
package struct ControllerVirtualMouse: Sendable {
    package static let stickDeadzone: Float = 0.14
    package static let maxCursorPixelsPerSec: Float = 1350.0
    package static let maxScrollNotchesPerSec: Float = 14.0
    package static let triggerClickThreshold: UInt8 = 128

    package struct Output: Equatable, Sendable {
        package let dx: Int16
        package let dy: Int16
        package let scrollV: Int16
        package let scrollH: Int16
        package let buttons: UInt8
        package let toggleKeyboard: Bool

        package var hasMovementOrScroll: Bool {
            dx != 0 || dy != 0 || scrollV != 0 || scrollH != 0
        }
    }

    private var remainderX: Float = 0
    private var remainderY: Float = 0
    private var remainderScrollV: Float = 0
    private var remainderScrollH: Float = 0
    private var lastYButtonPressed = false
    private var lastButtons: UInt8 = 0

    package init() {}

    package mutating func reset() {
        remainderX = 0
        remainderY = 0
        remainderScrollV = 0
        remainderScrollH = 0
        lastYButtonPressed = false
        lastButtons = 0
    }

    package mutating func step(report: GamepadReport, dtSeconds: Float) -> Output {
        let clampedDt = min(max(dtSeconds, 0.001), 0.05)
        let (dxInt, dyInt) = stepPointerDelta(rxRaw: report.rx, ryRaw: report.ry, dtSeconds: clampedDt)
        let (scrollV, scrollH) = stepScrollDelta(lxRaw: report.lx, lyRaw: report.ly, dtSeconds: clampedDt)
        let buttons = mapButtons(report: report)
        lastButtons = buttons
        let yDown = (report.buttons & 0x8000) != 0
        let toggleKeyboard = yDown && !lastYButtonPressed
        lastYButtonPressed = yDown
        return Output(dx: dxInt, dy: dyInt, scrollV: scrollV, scrollH: scrollH, buttons: buttons, toggleKeyboard: toggleKeyboard)
    }

    private mutating func stepPointerDelta(rxRaw: Int16, ryRaw: Int16, dtSeconds: Float) -> (Int16, Int16) {
        let rx = applyDeadzone(Float(rxRaw) / 32767.0)
        let ry = applyDeadzone(-Float(ryRaw) / 32767.0)
        let mag = hypot(rx, ry)
        let speed = Self.maxCursorPixelsPerSec * dtSeconds
        remainderX += mag > 0 ? (rx / mag) * (mag * mag) * speed : 0
        remainderY += mag > 0 ? (ry / mag) * (mag * mag) * speed : 0
        let dxInt = Int16(clamping: Int(remainderX.rounded(.towardZero)))
        let dyInt = Int16(clamping: Int(remainderY.rounded(.towardZero)))
        remainderX -= Float(dxInt)
        remainderY -= Float(dyInt)
        return (dxInt, dyInt)
    }

    private mutating func stepScrollDelta(lxRaw: Int16, lyRaw: Int16, dtSeconds: Float) -> (Int16, Int16) {
        let lx = applyDeadzone(Float(lxRaw) / 32767.0)
        let ly = applyDeadzone(Float(lyRaw) / 32767.0)
        let scrollScale = Self.maxScrollNotchesPerSec * Float(ProtocolConstants.scrollUnitsPerNotch) * dtSeconds
        remainderScrollV += ly * abs(ly) * scrollScale
        remainderScrollH += lx * abs(lx) * scrollScale
        let scrollV = Int16(clamping: Int(remainderScrollV.rounded(.towardZero)))
        let scrollH = Int16(clamping: Int(remainderScrollH.rounded(.towardZero)))
        remainderScrollV -= Float(scrollV)
        remainderScrollH -= Float(scrollH)
        return (scrollV, scrollH)
    }

    private func mapButtons(report: GamepadReport) -> UInt8 {
        var buttons: UInt8 = 0
        if (report.buttons & 0x1000) != 0 || report.rt >= Self.triggerClickThreshold {
            buttons |= ProtocolConstants.pointerButtonLeft
        }
        if (report.buttons & 0x2000) != 0 || report.lt >= Self.triggerClickThreshold {
            buttons |= ProtocolConstants.pointerButtonRight
        }
        if (report.buttons & 0x4000) != 0 {
            buttons |= ProtocolConstants.pointerButtonMiddle
        }
        return buttons
    }

    private func applyDeadzone(_ raw: Float) -> Float {
        let absVal = abs(raw)
        guard absVal > Self.stickDeadzone else { return 0 }
        let scaled = (absVal - Self.stickDeadzone) / (1.0 - Self.stickDeadzone)
        return raw >= 0 ? min(scaled, 1.0) : -min(scaled, 1.0)
    }
}
