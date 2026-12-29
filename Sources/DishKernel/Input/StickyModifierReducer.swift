// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// 3-state sticky modifier lifecycle for the soft keyboard accessory bar (`D-108`):
/// Tap once -> `armed` (applies to next key, then clears);
/// Tap again -> `locked` (stays held until tapped again or keyboard dismissed).
package enum StickyModifierState: Equatable, Hashable, Sendable {
    case off
    case armed
    case locked

    package var isActive: Bool {
        self != .off
    }

    package func next() -> StickyModifierState {
        switch self {
        case .off: .armed
        case .armed: .locked
        case .locked: .off
        }
    }
}

/// The 4 sticky modifier keys on the soft keyboard accessory bar.
package enum StickyModifierKey: String, Equatable, Hashable, Sendable, CaseIterable {
    case ctrl
    case alt
    case shift
    case win

    /// USB HID Keyboard Usage ID for the left variant of this modifier.
    package var hidUsage: UInt16 {
        switch self {
        case .ctrl: 0xE0
        case .shift: 0xE1
        case .alt: 0xE2
        case .win: 0xE3
        }
    }

    /// Satellite Protocol 7 modifier mask bit (`satModCtrl/Shift/Alt/Meta`).
    package var satelliteMaskBit: UInt8 {
        switch self {
        case .ctrl: 0x01
        case .shift: 0x02
        case .alt: 0x04
        case .win: 0x08
        }
    }

    /// Moonlight / `HidToWin32Vk` modifier mask bit (`0x01` Shift, `0x02` Ctrl, `0x04` Alt, `0x08` Meta).
    package var moonlightMaskBit: UInt8 {
        switch self {
        case .shift: 0x01
        case .ctrl: 0x02
        case .alt: 0x04
        case .win: 0x08
        }
    }
}

/// Pure `Foundation`-only sticky modifier state machine & ASCII-to-HID mapper.
package struct StickyModifierReducer: Equatable, Sendable {
    package private(set) var ctrl: StickyModifierState = .off
    package private(set) var alt: StickyModifierState = .off
    package private(set) var shift: StickyModifierState = .off
    package private(set) var win: StickyModifierState = .off

    package init() {}

    package func state(for key: StickyModifierKey) -> StickyModifierState {
        switch key {
        case .ctrl: ctrl
        case .alt: alt
        case .shift: shift
        case .win: win
        }
    }

    package var activeSatelliteMask: UInt8 {
        var mask: UInt8 = 0
        if ctrl.isActive {
            mask |= StickyModifierKey.ctrl.satelliteMaskBit
        }
        if shift.isActive {
            mask |= StickyModifierKey.shift.satelliteMaskBit
        }
        if alt.isActive {
            mask |= StickyModifierKey.alt.satelliteMaskBit
        }
        if win.isActive {
            mask |= StickyModifierKey.win.satelliteMaskBit
        }
        return mask
    }

    /// Modifier bitmask in Moonlight / `HidToWin32Vk` bit order (`0x01` Shift, `0x02` Ctrl,
    /// `0x04` Alt, `0x08` Meta) expected by `DesktopInputTarget.sendKeyboard`.
    package var activeMoonlightMask: UInt8 {
        var mask: UInt8 = 0
        if shift.isActive {
            mask |= StickyModifierKey.shift.moonlightMaskBit
        }
        if ctrl.isActive {
            mask |= StickyModifierKey.ctrl.moonlightMaskBit
        }
        if alt.isActive {
            mask |= StickyModifierKey.alt.moonlightMaskBit
        }
        if win.isActive {
            mask |= StickyModifierKey.win.moonlightMaskBit
        }
        return mask
    }

    package var hasActiveModifiers: Bool {
        activeSatelliteMask != 0
    }

    /// Cycles a modifier `off -> armed -> locked -> off`, returning whether a
    /// physical HID key-down (`true`), key-up (`false`), or no edge (`nil`) should fire.
    @discardableResult
    package mutating func toggle(_ key: StickyModifierKey) -> Bool? {
        let before = state(for: key)
        let after = before.next()
        set(after, for: key)
        if !before.isActive, after.isActive {
            return true
        }
        if before.isActive, !after.isActive {
            return false
        }
        return nil
    }

    /// Clears all `.armed` modifiers after a non-modifier key press and returns
    /// the keys that transitioned to `.off` so the caller can send HID key-up.
    @discardableResult
    package mutating func consumeArmed() -> [StickyModifierKey] {
        var released: [StickyModifierKey] = []
        for key in StickyModifierKey.allCases where state(for: key) == .armed {
            set(.off, for: key)
            released.append(key)
        }
        return released
    }

    /// Releases every active (`.armed` or `.locked`) modifier on keyboard dismiss
    /// or focus loss so no stuck Ctrl/Alt/Shift/Win can ever leak onto the PC.
    @discardableResult
    package mutating func releaseAll() -> [StickyModifierKey] {
        var released: [StickyModifierKey] = []
        for key in StickyModifierKey.allCases where state(for: key).isActive {
            set(.off, for: key)
            released.append(key)
        }
        return released
    }

    private mutating func set(_ next: StickyModifierState, for key: StickyModifierKey) {
        switch key {
        case .ctrl: ctrl = next
        case .alt: alt = next
        case .shift: shift = next
        case .win: win = next
        }
    }

    /// Maps an ASCII character to its USB HID Keyboard Usage ID + whether Shift is required.
    /// Used when sticky modifiers (`Ctrl`/`Alt`/`Win`) are active so chords like `Ctrl+C`
    /// or `Alt+Tab` travel as real HID keystrokes instead of UTF-8 text injection.
    package static func asciiToHidUsage(_ scalar: Unicode.Scalar) -> (usage: UInt16, needsShift: Bool)? {
        let code = scalar.value
        if code >= 0x61, code <= 0x7A {
            return (UInt16(0x04 + (code - 0x61)), false)
        }
        if code >= 0x41, code <= 0x5A {
            return (UInt16(0x04 + (code - 0x41)), true)
        }
        if code >= 0x31, code <= 0x39 {
            return (UInt16(0x1E + (code - 0x31)), false)
        }
        return asciiPunctuationToHid(code)
    }

    private static func asciiPunctuationToHid(_ code: UInt32) -> (usage: UInt16, needsShift: Bool)? {
        switch code {
        case 0x30: (0x27, false)
        case 0x0A, 0x0D: (0x28, false)
        case 0x1B: (0x29, false)
        case 0x08, 0x7F: (0x2A, false)
        case 0x09: (0x2B, false)
        case 0x20: (0x2C, false)
        case 0x2D: (0x2D, false)
        case 0x5F: (0x2D, true)
        case 0x3D: (0x2E, false)
        case 0x2B: (0x2E, true)
        case 0x5B: (0x2F, false)
        case 0x7B: (0x2F, true)
        case 0x5D: (0x30, false)
        case 0x7D: (0x30, true)
        case 0x5C: (0x31, false)
        case 0x7C: (0x31, true)
        case 0x3B: (0x33, false)
        case 0x3A: (0x33, true)
        case 0x27: (0x34, false)
        case 0x22: (0x34, true)
        case 0x60: (0x35, false)
        case 0x7E: (0x35, true)
        case 0x2C: (0x36, false)
        case 0x3C: (0x36, true)
        case 0x2E: (0x37, false)
        case 0x3E: (0x37, true)
        case 0x2F: (0x38, false)
        case 0x3F: (0x38, true)
        default: nil
        }
    }
}
