// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// USB HID Keyboard Usage Page (0x07) -> Windows Virtual Key (`VK_*`) mapping
/// shared by Protocol 7 `MSG_KEYBOARD` (`0x0019`) and Moonlight ENet keyboard
/// input (`0x00000003`/`0x00000004`).
package enum HidToWin32Vk {
    package static let modifierShift: UInt8 = 0x01
    package static let modifierControl: UInt8 = 0x02
    package static let modifierAlt: UInt8 = 0x04
    package static let modifierMeta: UInt8 = 0x08

    /// Maps a USB HID Keyboard usage ID (Page 0x07, e.g. `GCKeyCode.rawValue`)
    /// to its Win32 `VK_*` code, or nil if unmapped.
    package static func win32Vk(forHidUsage usage: UInt16) -> UInt16? {
        switch usage {
        case 0x04 ... 0x1D: UInt16(0x41 + (usage - 0x04)) // A..Z
        case 0x1E ... 0x26: UInt16(0x31 + (usage - 0x1E)) // 1..9
        case 0x27: 0x30 // 0
        case 0x28: 0x0D // Return
        case 0x29: 0x1B // Escape
        case 0x2A: 0x08 // Backspace
        case 0x2B: 0x09 // Tab
        case 0x2C: 0x20 // Space
        case 0x2D: 0xBD // Minus
        case 0x2E: 0xBB // Equal
        case 0x2F: 0xDB // Left Bracket
        case 0x30: 0xDD // Right Bracket
        case 0x31: 0xDC // Backslash
        case 0x33: 0xBA // Semicolon
        case 0x34: 0xDE // Quote
        case 0x35: 0xC0 // Grave
        case 0x36: 0xBC // Comma
        case 0x37: 0xBE // Period
        case 0x38: 0xBF // Slash
        case 0x39: 0x14 // Caps Lock
        case 0x3A ... 0x45: UInt16(0x70 + (usage - 0x3A)) // F1..F12
        default: extendedWin32Vk(forHidUsage: usage)
        }
    }

    private static func extendedWin32Vk(forHidUsage usage: UInt16) -> UInt16? {
        switch usage {
        case 0x46: 0x2C // Print Screen
        case 0x47: 0x91 // Scroll Lock
        case 0x48: 0x13 // Pause
        case 0x49: 0x2D // Insert
        case 0x4A: 0x24 // Home
        case 0x4B: 0x21 // Page Up
        case 0x4C: 0x2E // Delete Forward
        case 0x4D: 0x23 // End
        case 0x4E: 0x22 // Page Down
        case 0x4F: 0x27 // Right Arrow
        case 0x50: 0x25 // Left Arrow
        case 0x51: 0x28 // Down Arrow
        case 0x52: 0x26 // Up Arrow
        case 0xE0: 0xA2 // Left Control
        case 0xE1: 0xA0 // Left Shift
        case 0xE2: 0xA4 // Left Alt
        case 0xE3: 0x5B // Left GUI / Win
        case 0xE4: 0xA3 // Right Control
        case 0xE5: 0xA1 // Right Shift
        case 0xE6: 0xA5 // Right Alt
        case 0xE7: 0x5C // Right GUI / Win
        default: nil
        }
    }
}
