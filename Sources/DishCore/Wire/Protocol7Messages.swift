// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Protocol 7 UDP control-plane payloads (`0x0016` 24 B + `0x0019`–`0x0020`,
/// matching `satellite/src/core/types.h` byte-for-byte) and QR pairing URI.
package enum Protocol7Wire {

    // MARK: - Typed wire payloads

    /// `0x0019 MSG_KEYBOARD` (10 B):
    /// `hidUsage(u16 LE) | flags(u8) | modifiers(u8) | seq(u16 LE) | eventTimeUs(u32 LE)`.
    /// Modifiers use Satellite bit order (`0x01` Ctrl, `0x02` Shift, `0x04` Alt, `0x08` Meta).
    package struct KeyboardEvent: Equatable, Sendable {
        package static let flagKeyDown: UInt8 = ProtocolConstants.keyboardFlagDown
        package static let flagRepeat: UInt8 = ProtocolConstants.keyboardFlagRepeat
        package static let flagReleaseAll: UInt8 = ProtocolConstants.keyboardFlagReleaseAll

        package var hidUsage: UInt16
        package var flags: UInt8
        package var modifiers: UInt8
        package var seq: UInt16
        package var eventTimeUs: UInt32

        package init(
            hidUsage: UInt16,
            flags: UInt8,
            modifiers: UInt8 = 0,
            seq: UInt16 = 0,
            eventTimeUs: UInt32 = 0
        ) {
            self.hidUsage = hidUsage
            self.flags = flags
            self.modifiers = modifiers
            self.seq = seq
            self.eventTimeUs = eventTimeUs
        }

        package var isDown: Bool {
            (flags & Self.flagKeyDown) != 0
        }
    }

    /// `0x001B MSG_POINTER_ABS` (16 B):
    /// `xNorm(u16 LE) | yNorm(u16 LE) | buttons(u8) | flags(u8) | wheelV(i16 LE) | wheelH(i16 LE) | seq(u16 LE) | eventTimeUs(u32 LE)`.
    package struct PointerAbsEvent: Equatable, Sendable {
        package var xNorm: UInt16
        package var yNorm: UInt16
        package var buttons: UInt8
        package var flags: UInt8
        package var wheelV: Int16
        package var wheelH: Int16
        package var seq: UInt16
        package var eventTimeUs: UInt32

        package init(
            xNorm: UInt16,
            yNorm: UInt16,
            buttons: UInt8 = 0,
            flags: UInt8 = ProtocolConstants.pointerAbsFlagHasMove | ProtocolConstants.pointerAbsFlagHasButtons,
            wheelV: Int16 = 0,
            wheelH: Int16 = 0,
            seq: UInt16 = 0,
            eventTimeUs: UInt32 = 0
        ) {
            self.xNorm = xNorm
            self.yNorm = yNorm
            self.buttons = buttons
            self.flags = flags
            self.wheelV = wheelV
            self.wheelH = wheelH
            self.seq = seq
            self.eventTimeUs = eventTimeUs
        }
    }

    /// `0x001C MSG_POINTER_REL` (14 B):
    /// `dx(i16 LE) | dy(i16 LE) | buttons(u8) | flags(u8) | wheelV(i16 LE) | wheelH(i16 LE) | eventTimeUs(u32 LE)`.
    package struct PointerRelEvent: Equatable, Sendable {
        package var dx: Int16
        package var dy: Int16
        package var buttons: UInt8
        package var flags: UInt8
        package var wheelV: Int16
        package var wheelH: Int16
        package var eventTimeUs: UInt32

        package init(
            dx: Int16 = 0,
            dy: Int16 = 0,
            buttons: UInt8 = 0,
            flags: UInt8 = ProtocolConstants.pointerRelFlagHasButtons,
            wheelV: Int16 = 0,
            wheelH: Int16 = 0,
            eventTimeUs: UInt32 = 0
        ) {
            self.dx = dx
            self.dy = dy
            self.buttons = buttons
            self.flags = flags
            self.wheelV = wheelV
            self.wheelH = wheelH
            self.eventTimeUs = eventTimeUs
        }
    }

    /// `0x001D MSG_TOUCH` contact (14 B):
    /// `pointerId(u32 LE) | eventType(u8) | rotationDeg(u8) | xNorm(u16 LE) | yNorm(u16 LE) | pressure(u16 LE) | contactRadius(u16 LE)`.
    package struct TouchContact: Equatable, Sendable {
        package var pointerId: UInt32
        package var eventType: UInt8
        package var rotationDeg: UInt8
        package var xNorm: UInt16
        package var yNorm: UInt16
        package var pressure: UInt16
        package var contactRadius: UInt16

        package init(
            pointerId: UInt32,
            eventType: UInt8,
            rotationDeg: UInt8 = ProtocolConstants.touchRotationUnknown,
            xNorm: UInt16,
            yNorm: UInt16,
            pressure: UInt16 = 0xFFFF,
            contactRadius: UInt16 = 0
        ) {
            self.pointerId = pointerId
            self.eventType = eventType
            self.rotationDeg = rotationDeg
            self.xNorm = xNorm
            self.yNorm = yNorm
            self.pressure = pressure
            self.contactRadius = contactRadius
        }
    }

    /// `0x001E MSG_PEN` (18 B):
    /// `eventType(u8) | toolAndButtons(u8) | xNorm(u16 LE) | yNorm(u16 LE) | pressure(u16 LE)
    ///  | tiltXDeg(i16 LE) | tiltYDeg(i16 LE) | rotationDeg(u16 LE) | eventTimeUs(u32 LE)`.
    package struct PenEvent: Equatable, Sendable {
        package var eventType: UInt8
        package var toolAndButtons: UInt8
        package var xNorm: UInt16
        package var yNorm: UInt16
        package var pressure: UInt16
        package var tiltXDeg: Int16
        package var tiltYDeg: Int16
        package var rotationDeg: UInt16
        package var eventTimeUs: UInt32

        package init(
            eventType: UInt8,
            toolAndButtons: UInt8 = 0x01,
            xNorm: UInt16,
            yNorm: UInt16,
            pressure: UInt16,
            tiltXDeg: Int16 = ProtocolConstants.penTiltUnknown,
            tiltYDeg: Int16 = ProtocolConstants.penTiltUnknown,
            rotationDeg: UInt16 = ProtocolConstants.penRotationUnknown,
            eventTimeUs: UInt32 = 0
        ) {
            self.eventType = eventType
            self.toolAndButtons = toolAndButtons
            self.xNorm = xNorm
            self.yNorm = yNorm
            self.pressure = pressure
            self.tiltXDeg = tiltXDeg
            self.tiltYDeg = tiltYDeg
            self.rotationDeg = rotationDeg
            self.eventTimeUs = eventTimeUs
        }
    }

    /// `0x001F MSG_CLIPBOARD` (10 + N B, BIG-ENDIAN header):
    /// `transferId(u32 BE) | chunkIdx(u16 BE) | chunkTotal(u16 BE) | flags(u8) | mimeType(u8) | utf8Payload`.
    package struct ClipboardChunk: Equatable, Sendable {
        package var transferId: UInt32
        package var chunkIdx: UInt16
        package var chunkTotal: UInt16
        package var flags: UInt8
        package var mimeType: UInt8
        package var payload: Data

        package init(
            transferId: UInt32,
            chunkIdx: UInt16 = 0,
            chunkTotal: UInt16 = 1,
            flags: UInt8 = 0,
            mimeType: UInt8 = 0,
            payload: Data
        ) {
            self.transferId = transferId
            self.chunkIdx = chunkIdx
            self.chunkTotal = chunkTotal
            self.flags = flags
            self.mimeType = mimeType
            self.payload = payload
        }
    }

    /// `0x0020 MSG_SESSION_MODE` (8 B, BIG-ENDIAN `flags` & `screenEpoch`):
    /// `mode(u8: 0=desktop, 1=game) | reason(u8) | flags(u16 BE) | screenEpoch(u32 BE)`.
    package struct SessionModeMessage: Equatable, Sendable {
        package var mode: SessionInputMode
        package var reason: UInt8
        package var flags: UInt16
        package var screenEpoch: UInt32

        package init(
            mode: SessionInputMode,
            reason: UInt8 = ProtocolConstants.sessionModeReasonUser,
            flags: UInt16 = 0,
            screenEpoch: UInt32 = 0
        ) {
            self.mode = mode
            self.reason = reason
            self.flags = flags
            self.screenEpoch = screenEpoch
        }
    }
}

/// Protocol 7 QR pairing URI (`dish://pair?host=<ip>&port=<p>&pin=<pin>&fp=<sha256>&mid=<mid>&mac=<mac>`).
package struct Protocol7QrUri: Equatable, Sendable {
    package let host: String
    package let port: UInt16
    package let pin: String
    package let certFingerprint: String?
    package let machineId: String?
    package let macAddress: String?

    package static func parse(_ raw: String) -> Protocol7QrUri? {
        guard let components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "dish",
              components.host?.lowercased() == "pair" else { return nil }
        let items = Dictionary(
            (components.queryItems ?? []).compactMap { item in
                item.value.map { (item.name.lowercased(), $0) }
            },
            uniquingKeysWith: { _, last in last }
        )
        guard let host = items["host"], !host.isEmpty,
              let pin = items["pin"], !pin.isEmpty else { return nil }
        let port = items["port"].flatMap(UInt16.init) ?? 9443
        return Protocol7QrUri(
            host: host,
            port: port,
            pin: pin,
            certFingerprint: items["fp"],
            machineId: items["mid"],
            macAddress: normalizeMacAddress(items["mac"])
        )
    }
}
