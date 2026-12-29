// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-allocation pure state machines for Play gamepad chords and Desktop Mode
// virtual mouse mapping (`D-99`, `D-108`, `LH-XPLAT-10`):
// - Hold Start >= 800 ms toggles Game / Desktop Mode with 0 leaked Start packets.
// - Short Start press (< 800 ms) emits a clean synthetic Start tap on release.
// - LB + RB + Select + Start toggles the Command Overlay with 0 leaked buttons.
// - Desktop Mode maps virtual mouse, scroll, buttons 1-5, D-Pad arrows, and Y keyboard.

import Foundation

/// Outcome of filtering one gamepad report through `HoldStartSuppressor`.
package struct HoldStartFilterResult: Equatable, Sendable {
    package var wireReport: GamepadReport
    package var emitSyntheticTap: Bool
    package var modeToggled: Bool

    package init(wireReport: GamepadReport, emitSyntheticTap: Bool = false, modeToggled: Bool = false) {
        self.wireReport = wireReport
        self.emitSyntheticTap = emitSyntheticTap
        self.modeToggled = modeToggled
    }
}

/// Zero-allocation Start-button hold suppressor executed directly on `PadFeed`'s
/// publishing path so `Hold Start 800 ms` never leaks Start into the active game.
package struct HoldStartSuppressor: Equatable, Sendable {
    package static let holdThresholdNs: UInt64 = 800_000_000
    package static let startBit: UInt16 = WireButton.start.bit

    private var startPressedSinceNs: UInt64?
    private var holdFired = false

    package init() {}

    package mutating func reset() {
        startPressedSinceNs = nil
        holdFired = false
    }

    package mutating func filter(report: GamepadReport, nowNs: UInt64) -> HoldStartFilterResult {
        let startDown = (report.buttons & Self.startBit) != 0
        let wire = report.strippingButtons(Self.startBit)

        if startDown {
            guard let since = startPressedSinceNs else {
                startPressedSinceNs = nowNs
                holdFired = false
                return HoldStartFilterResult(wireReport: wire)
            }
            if !holdFired, nowNs >= since, (nowNs &- since) >= Self.holdThresholdNs {
                holdFired = true
                return HoldStartFilterResult(wireReport: wire, modeToggled: true)
            }
            return HoldStartFilterResult(wireReport: wire)
        }

        guard startPressedSinceNs != nil else {
            return HoldStartFilterResult(wireReport: report)
        }
        let wasHold = holdFired
        startPressedSinceNs = nil
        holdFired = false
        return HoldStartFilterResult(wireReport: wire, emitSyntheticTap: !wasHold)
    }

    /// Evaluates elapsed hold duration when no new HID reports arrive while Start is held still.
    package mutating func pollHoldExpiry(nowNs: UInt64) -> Bool {
        guard let since = startPressedSinceNs, !holdFired, nowNs >= since else {
            return false
        }
        if (nowNs &- since) >= Self.holdThresholdNs {
            holdFired = true
            return true
        }
        return false
    }
}

/// Edge-triggered D-108 overlay summon chord (`LB + RB + Select + Start`) with zero button leak.
package struct OverlayChordDetector: Equatable, Sendable {
    package static let chordMask: UInt16 = WireButton.leftShoulder.bit
        | WireButton.rightShoulder.bit
        | WireButton.back.bit
        | WireButton.start.bit

    private var latched = false

    package init() {}

    package mutating func reset() {
        latched = false
    }

    package mutating func filter(report: GamepadReport) -> (wireReport: GamepadReport, triggered: Bool) {
        let allDown = (report.buttons & Self.chordMask) == Self.chordMask
        if allDown {
            let fire = !latched
            latched = true
            return (report.strippingButtons(Self.chordMask), fire)
        }
        if latched {
            let anyChordDown = (report.buttons & Self.chordMask) != 0
            if anyChordDown {
                return (report.strippingButtons(Self.chordMask), false)
            }
            latched = false
        }
        return (report, false)
    }
}

/// Full Desktop Mode controller-to-pointer/keyboard button state (`D-99`).
package struct DesktopVirtualMouseFrame: Equatable, Sendable {
    package var dx: Int16
    package var dy: Int16
    package var scrollH: Int16
    package var scrollV: Int16
    package var buttons: UInt8
    package var dpadMask: UInt8
    package var toggleVirtualKeyboard: Bool

    package var hasMotion: Bool {
        dx != 0 || dy != 0 || scrollH != 0 || scrollV != 0
    }

    package init(
        dx: Int16 = 0,
        dy: Int16 = 0,
        scrollH: Int16 = 0,
        scrollV: Int16 = 0,
        buttons: UInt8 = 0,
        dpadMask: UInt8 = 0,
        toggleVirtualKeyboard: Bool = false
    ) {
        self.dx = dx
        self.dy = dy
        self.scrollH = scrollH
        self.scrollV = scrollV
        self.buttons = buttons
        self.dpadMask = dpadMask
        self.toggleVirtualKeyboard = toggleVirtualKeyboard
    }
}

/// Stateful D-99 Desktop Mode controller mapper (sticks, A/R2, B/L2, X, Y, LB, RB, D-Pad).
package struct DesktopVirtualMouseMapper: Equatable, Sendable {
    package static let triggerClickThreshold: UInt8 = 128
    package static let defaultDeadzone = 4000
    package static let dpadArrowUsages: [(bit: UInt8, hidUsage: UInt16)] = [
        (0x01, 0x0052),
        (0x02, 0x0051),
        (0x04, 0x0050),
        (0x08, 0x004F)
    ]

    private var lastYPressed = false

    package init() {}

    package mutating func reset() {
        lastYPressed = false
    }

    package mutating func map(
        report: GamepadReport,
        deadzone: Int = DesktopVirtualMouseMapper.defaultDeadzone,
        cursorSpeed: Double = 3.5,
        scrollSpeed: Double = 6.0
    ) -> DesktopVirtualMouseFrame {
        let dx = Int16(clamping: Int((Self.curvedAxis(report.rx, deadzone: deadzone) * cursorSpeed).rounded()))
        let dy = Int16(clamping: Int((-Self.curvedAxis(report.ry, deadzone: deadzone) * cursorSpeed).rounded()))
        let scrollH = Int16(clamping: Int((Self.curvedAxis(report.lx, deadzone: deadzone) * scrollSpeed).rounded()))
        let scrollV = Int16(clamping: Int((Self.curvedAxis(report.ly, deadzone: deadzone) * scrollSpeed).rounded()))

        var buttons: UInt8 = 0
        if (report.buttons & WireButton.faceA.bit) != 0 || report.rt >= Self.triggerClickThreshold {
            buttons |= ProtocolConstants.pointerButtonLeft
        }
        if (report.buttons & WireButton.faceB.bit) != 0 || report.lt >= Self.triggerClickThreshold {
            buttons |= ProtocolConstants.pointerButtonRight
        }
        if (report.buttons & WireButton.faceX.bit) != 0 {
            buttons |= ProtocolConstants.pointerButtonMiddle
        }
        if (report.buttons & WireButton.leftShoulder.bit) != 0 {
            buttons |= ProtocolConstants.pointerButtonX1
        }
        if (report.buttons & WireButton.rightShoulder.bit) != 0 {
            buttons |= ProtocolConstants.pointerButtonX2
        }

        let yPressed = (report.buttons & WireButton.faceY.bit) != 0
        let toggleKeyboard = yPressed && !lastYPressed
        lastYPressed = yPressed

        let dpadMask = UInt8(truncatingIfNeeded: report.buttons & 0x000F)
        return DesktopVirtualMouseFrame(
            dx: dx,
            dy: dy,
            scrollH: scrollH,
            scrollV: scrollV,
            buttons: buttons,
            dpadMask: dpadMask,
            toggleVirtualKeyboard: toggleKeyboard
        )
    }

    private static func curvedAxis(_ raw: Int16, deadzone: Int) -> Double {
        let value = Int(raw)
        guard abs(value) > deadzone else { return 0 }
        let scaled = Double(abs(value) - deadzone) / Double(32767 - deadzone)
        return copysign(scaled * scaled, Double(value))
    }
}
