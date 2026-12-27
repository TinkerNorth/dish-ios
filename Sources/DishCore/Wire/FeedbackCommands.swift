// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The version-2 feedback return paths, decoded (contract §UDP messages).
// Both carry a whole state, last value wins, and the satellite replays each
// on a session's first datagram, so a repeated value is the same state.

import Foundation

/// Inline fixed 11-byte DualSense adaptive trigger effect block with ZERO heap
/// allocations and zero SwiftLint large-tuple violations.
package struct TriggerEffectBlock: Equatable, Sendable {
    package static let byteCount = ProtocolConstants.triggerEffectBlockBytes

    private let low: UInt64
    private let high: UInt32

    /// Read 11 bytes directly from `raw` at `offset` with zero heap allocation.
    package init(from raw: UnsafeRawBufferPointer, offset: Int) {
        var lo: UInt64 = 0
        var idx = 0
        while idx < 8 {
            lo |= UInt64(raw[offset + idx]) << UInt64(idx * 8)
            idx += 1
        }
        let hi = UInt32(raw[offset + 8])
            | (UInt32(raw[offset + 9]) << 8)
            | (UInt32(raw[offset + 10]) << 16)
        low = lo
        high = hi
    }

    /// Cold convenience initializer from a byte array (padded with 0 if short).
    package init(_ bytes: [UInt8]) {
        var lo: UInt64 = 0
        var hi: UInt32 = 0
        let limit = min(bytes.count, Self.byteCount)
        var idx = 0
        while idx < limit {
            if idx < 8 {
                lo |= UInt64(bytes[idx]) << UInt64(idx * 8)
            } else {
                hi |= UInt32(bytes[idx]) << UInt32((idx - 8) * 8)
            }
            idx += 1
        }
        low = lo
        high = hi
    }

    package subscript(_ index: Int) -> UInt8 {
        if index < 8 {
            return UInt8(truncatingIfNeeded: low >> UInt64(index * 8))
        }
        return UInt8(truncatingIfNeeded: high >> UInt32((index - 8) * 8))
    }

    /// Cold conversion to `[UInt8]` for actuator bridges and test assertions.
    package var bytes: [UInt8] {
        [
            self[0], self[1], self[2], self[3], self[4], self[5],
            self[6], self[7], self[8], self[9], self[10]
        ]
    }
}

/// Decoded MSG_TRIGGER_EFFECTS (0x0010): the game's DualSense trigger-effect
/// fields, one inline 11-byte block per trigger, forwarded verbatim with ZERO
/// heap allocations on `parse`.
package struct TriggerEffectsCommand: Equatable, Sendable {
    package let controllerIndex: UInt8
    package let leftBlock: TriggerEffectBlock
    package let rightBlock: TriggerEffectBlock

    package var left: [UInt8] {
        leftBlock.bytes
    }

    package var right: [UInt8] {
        rightBlock.bytes
    }

    package init(controllerIndex: UInt8, left: TriggerEffectBlock, right: TriggerEffectBlock) {
        self.controllerIndex = controllerIndex
        leftBlock = left
        rightBlock = right
    }

    package init(controllerIndex: UInt8, left: [UInt8], right: [UInt8]) {
        self.controllerIndex = controllerIndex
        leftBlock = TriggerEffectBlock(left)
        rightBlock = TriggerEffectBlock(right)
    }

    /// Parse `ctrlIdx(1) + left(11) + right(11)`; nil on truncation, zero heap allocation.
    package static func parse(_ payload: Data) -> TriggerEffectsCommand? {
        guard payload.count >= ProtocolConstants.triggerEffectsPayloadBytes else { return nil }
        let block = ProtocolConstants.triggerEffectBlockBytes
        return payload.withUnsafeBytes { raw in
            let index = raw[0]
            let left = TriggerEffectBlock(from: raw, offset: 1)
            let right = TriggerEffectBlock(from: raw, offset: 1 + block)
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
