// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The version-2 feedback return paths, decoded (contract §UDP messages).
// Both carry a whole state, last value wins, and the satellite replays each
// on a session's first datagram, so a repeated value is the same state.

import Foundation

/// Decoded MSG_TRIGGER_EFFECTS (0x0010): the game's DualSense trigger-effect
/// fields, one 11-byte block per trigger, forwarded verbatim. The bytes are
/// the pad firmware's vocabulary (mode byte plus ten parameters); nothing
/// here interprets them.
package struct TriggerEffectsCommand: Equatable {
    package let controllerIndex: UInt8
    package let left: [UInt8]
    package let right: [UInt8]

    package init(controllerIndex: UInt8, left: [UInt8], right: [UInt8]) {
        self.controllerIndex = controllerIndex
        self.left = left
        self.right = right
    }

    /// Parse `ctrlIdx(1) + left(11) + right(11)`; nil on truncation. Extra
    /// trailing bytes are ignored, as a newer server may append fields.
    package static func parse(_ payload: Data) -> TriggerEffectsCommand? {
        guard payload.count >= ProtocolConstants.triggerEffectsPayloadBytes else { return nil }
        let block = ProtocolConstants.triggerEffectBlockBytes
        return payload.withUnsafeBytes { raw in
            let index = raw[0]
            let left = Array(raw[1 ..< 1 + block])
            let right = Array(raw[1 + block ..< 1 + 2 * block])
            return TriggerEffectsCommand(controllerIndex: index, left: left, right: right)
        }
    }
}

/// Decoded MSG_PLAYER_LEDS (0x0011): the player-indicator bitmask, bit 0 the
/// leftmost LED (DualSense bits 0-4, Switch Pro bits 0-3).
package struct PlayerLedsCommand: Equatable {
    package let controllerIndex: UInt8
    package let ledMask: UInt8

    package init(controllerIndex: UInt8, ledMask: UInt8) {
        self.controllerIndex = controllerIndex
        self.ledMask = ledMask
    }

    /// Parse `ctrlIdx(1) + ledMask(1)`; nil on truncation, zero heap allocation.
    package static func parse(_ payload: Data) -> PlayerLedsCommand? {
        guard payload.count >= ProtocolConstants.playerLedsPayloadBytes else { return nil }
        return PlayerLedsCommand(controllerIndex: payload.byte(0), ledMask: payload.byte(1))
    }

    /// The player number the mask spells, for a pad whose LEDs a framework
    /// drives by player index rather than by bit. The standard patterns light
    /// one LED per player (DualSense: centre, then outward; Switch Pro: from
    /// the left), so the count of lit LEDs is the player, capped at four.
    /// Zero lit LEDs is "no player".
    package var playerNumber: Int {
        min(ledMask.nonzeroBitCount, 4)
    }
}

/// Decoded MSG_POINTER_REFUSED (0x0017, protocol 5): Windows UIPI paused
/// non-elevated pointer injection over an elevated or UAC foreground window
/// (`state == 1`) or cleared (`state == 0`).
package struct PointerRefusedCommand: Equatable {
    package let state: UInt8

    package var isRefused: Bool {
        state != 0
    }

    package init(state: UInt8) {
        self.state = state
    }

    /// Parse strict 1-byte `state(1)` (`0` = cleared, `1` = refused); nil for
    /// any other length or undefined state byte.
    package static func parse(_ payload: Data) -> PointerRefusedCommand? {
        guard payload.count == ProtocolConstants.pointerRefusedPayloadBytes,
              let first = payload.first,
              first == 0 || first == 1 else { return nil }
        return PointerRefusedCommand(state: first)
    }
}

/// Decoded MSG_SCREEN_STATE (0x0018, protocol 6): the PC's current screen epoch
/// (`screenEpoch(u32 BE)`). Extra trailing bytes are ignored.
package struct ScreenStateCommand: Equatable, Sendable {
    package let screenEpoch: UInt32

    package init(screenEpoch: UInt32) {
        self.screenEpoch = screenEpoch
    }

    package static func parse(_ payload: Data) -> ScreenStateCommand? {
        guard payload.count >= ProtocolConstants.screenStatePayloadBytes else { return nil }
        let epoch = UInt32(payload.byte(0)) << 24
            | UInt32(payload.byte(1)) << 16
            | UInt32(payload.byte(2)) << 8
            | UInt32(payload.byte(3))
        return ScreenStateCommand(screenEpoch: epoch)
    }
}
