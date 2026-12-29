// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Protocol 7 & 8 opcodes, flags, payload sizes, and structured error codes
/// extracted from `ProtocolConstants.swift` to stay within the 500-line file budget.
package extension ProtocolConstants {

    // MARK: - Version Gates

    /// Whether a settled session speaks protocol 7: 24-byte MSG_POINTER,
    /// keyboard/text/pointer/touch/pen/clipboard/session-mode (`0x0019`–`0x0020`).
    @inlinable
    static func settledSpeaksV7(_ settledVersion: Int) -> Bool {
        settledVersion >= 7
    }

    /// Whether a settled session speaks protocol 8: multi-stream `/api/screen/streams`,
    /// virtual displays, per-stream input policy, and panic mute.
    @inlinable
    static func settledSpeaksV8(_ settledVersion: Int) -> Bool {
        settledVersion >= 8
    }

    // MARK: - Protocol 7 UDP Opcodes

    /// c→s (version 7): keyboard key down/up (`10 B`).
    static let msgKeyboard: UInt16 = 0x0019
    /// c→s (version 7): UTF-8 text injection (`4 + N B`).
    static let msgText: UInt16 = 0x001A
    /// c→s (version 7): absolute normalized pointer (`16 B`).
    static let msgPointerAbs: UInt16 = 0x001B
    /// c→s (version 7): relative hardware/virtual-mouse pointer (`14 B`).
    static let msgPointerRel: UInt16 = 0x001C
    /// c→s (version 7): multi-touch screen contacts (`4 + 14*N B`).
    static let msgTouch: UInt16 = 0x001D
    /// c→s (version 7): Apple Pencil / stylus input (`18 B`).
    static let msgPen: UInt16 = 0x001E
    /// bidirectional (version 7): chunked clipboard sync (`10 + N B`).
    static let msgClipboard: UInt16 = 0x001F
    /// bidirectional (version 7): Desktop Mode (`0`) vs Game Mode (`1`) (`8 B`).
    static let msgSessionMode: UInt16 = 0x0020

    // MARK: - Protocol 7 Wire Flags & Payload Sizes

    /// Satellite `MSG_KEYBOARD` (`0x0019`) modifier bit order (differs from Moonlight!).
    static let satModCtrl: UInt8 = 0x01
    static let satModShift: UInt8 = 0x02
    static let satModAlt: UInt8 = 0x04
    static let satModMeta: UInt8 = 0x08
    /// `MSG_KEYBOARD` (`0x0019`) flags bits.
    static let keyboardFlagDown: UInt8 = 0x01
    static let keyboardFlagRepeat: UInt8 = 0x02
    static let keyboardFlagReleaseAll: UInt8 = 0x04
    /// `MSG_POINTER_ABS` (`0x001B`) flags bits (MUST be non-zero on wire).
    static let pointerAbsFlagHasMove: UInt8 = 0x01
    static let pointerAbsFlagHasButtons: UInt8 = 0x02
    static let pointerAbsFlagHasScroll: UInt8 = 0x04
    /// `MSG_POINTER_REL` (`0x001C`) flags bits.
    static let pointerRelFlagRawGame: UInt8 = 0x01
    static let pointerRelFlagHasButtons: UInt8 = 0x02
    /// Protocol 7 touch, pen, text, clipboard, and session-mode constants.
    static let textMaxUtf8Bytes = 256
    static let touchMaxContacts = 10
    static let touchRotationUnknown: UInt8 = 0xFF
    static let penTiltUnknown: Int16 = 0x7FFF
    static let penRotationUnknown: UInt16 = 0xFFFF
    static let clipboardMaxChunkBytes = 1400
    static let clipboardFlagRequestSync: UInt8 = 0x01
    static let clipboardFlagAck: UInt8 = 0x02
    static let sessionModeReasonAuto: UInt8 = 0
    static let sessionModeReasonUser: UInt8 = 1
    static let sessionModeReasonLaunch: UInt8 = 2
    static let sessionModeReasonExit: UInt8 = 3
    /// MSG_POINTER (0x0016) extended Protocol 7 size: 18 B v5 + scrollH(i16 LE) + eventTimeUs(u32 LE) = 24 B.
    static let pointerPayloadBytesV7 = 24
    /// Protocol 7 fixed message payload sizes (`0x0019`–`0x0020`).
    static let keyboardPayloadBytes = 10
    static let textHeaderBytes = 4
    static let pointerAbsPayloadBytes = 16
    static let pointerRelPayloadBytes = 14
    static let touchHeaderBytes = 4
    static let touchContactBytes = 14
    static let penPayloadBytes = 18
    static let clipboardHeaderBytes = 10
    static let sessionModePayloadBytes = 8

    // MARK: - Protocol 8 Structured Error Codes & Pairing Rate Limit

    static let v8ErrorForbidden = "FORBIDDEN"
    static let v8ErrorTakeoverRequiresAdmin = "TAKEOVER_REQUIRES_ADMIN"
    static let v8ErrorUnknownDisplay = "UNKNOWN_DISPLAY"
    static let v8ErrorUnknownApp = "UNKNOWN_APP"
    static let v8ErrorUnknownTarget = "UNKNOWN_TARGET"
    static let v8ErrorVirtualDisplayLimitReached = "VIRTUAL_DISPLAY_LIMIT_REACHED"
    static let v8ErrorVirtualDisplayDriverOutdated = "VIRTUAL_DISPLAY_DRIVER_OUTDATED"
    static let v8ErrorSessionStartedByOther = "SESSION_STARTED_BY_OTHER"
    static let v8ErrorStreamLimitReached = "STREAM_LIMIT_REACHED"
    static let v8ErrorCastLimitReached = "CAST_LIMIT_REACHED"
    static let v8ErrorNothingPlayable = "NOTHING_PLAYABLE"
    static let v8ErrorEncoderCapacityExhausted = "ENCODER_CAPACITY_EXHAUSTED"
    static let v8ErrorVirtualDisplayDriverUnavailable = "VIRTUAL_DISPLAY_DRIVER_UNAVAILABLE"
    /// Pairing error strings returned on HTTP 403 / 429 (`dish-mac#153`).
    static let pairErrorPairingWindowClosed = "pairingWindowClosed"
    static let pairErrorRateLimited = "rateLimited"
    static let pairErrorPinBurned = "pinBurned"
}
