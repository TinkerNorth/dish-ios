// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Protocol 7 UDP control-plane payloads (`0x0016` 24 B + `0x0019`–`0x0020`,
/// strictly collision-free with `0x0018 MSG_SCREEN_STATE`) and QR pairing URI.
package enum Protocol7Wire {

    // MARK: - Typed wire payloads

    package struct KeyboardEvent: Equatable, Sendable {
        package static let flagKeyDown: UInt8 = 0x01
        package static let flagRepeat: UInt8 = 0x02

        package var flags: UInt8
        package var hidUsage: UInt16
        package var modifiers: UInt8
        package var keyCode: UInt16
        package var eventTimeUs: UInt32

        package init(flags: UInt8, hidUsage: UInt16, modifiers: UInt8 = 0, keyCode: UInt16 = 0, eventTimeUs: UInt32 = 0) {
            self.flags = flags
            self.hidUsage = hidUsage
            self.modifiers = modifiers
            self.keyCode = keyCode
            self.eventTimeUs = eventTimeUs
        }

        package var isDown: Bool {
            (flags & Self.flagKeyDown) != 0
        }
    }

    package struct PointerAbsEvent: Equatable, Sendable {
        package var buttons: UInt8
        package var flags: UInt8
        package var xNorm: UInt16
        package var yNorm: UInt16
        package var scrollV: Int16
        package var scrollH: Int16
        package var displayIdx: UInt16
        package var eventTimeUs: UInt32

        package init(
            buttons: UInt8 = 0,
            flags: UInt8 = 0,
            xNorm: UInt16,
            yNorm: UInt16,
            scrollV: Int16 = 0,
            scrollH: Int16 = 0,
            displayIdx: UInt16 = 0,
            eventTimeUs: UInt32 = 0
        ) {
            self.buttons = buttons
            self.flags = flags
            self.xNorm = xNorm
            self.yNorm = yNorm
            self.scrollV = scrollV
            self.scrollH = scrollH
            self.displayIdx = displayIdx
            self.eventTimeUs = eventTimeUs
        }
    }

    package struct PointerRelEvent: Equatable, Sendable {
        package var buttons: UInt8
        package var flags: UInt8
        package var dx: Int16
        package var dy: Int16
        package var scrollV: Int16
        package var scrollH: Int16
        package var eventTimeUs: UInt32

        package init(
            buttons: UInt8 = 0,
            flags: UInt8 = 0,
            dx: Int16 = 0,
            dy: Int16 = 0,
            scrollV: Int16 = 0,
            scrollH: Int16 = 0,
            eventTimeUs: UInt32 = 0
        ) {
            self.buttons = buttons
            self.flags = flags
            self.dx = dx
            self.dy = dy
            self.scrollV = scrollV
            self.scrollH = scrollH
            self.eventTimeUs = eventTimeUs
        }
    }

    package struct TouchContact: Equatable, Sendable {
        package var contactId: UInt32
        package var phase: UInt8
        package var xNorm: UInt16
        package var yNorm: UInt16
        package var pressure: UInt16
        package var radius: UInt16

        package init(contactId: UInt32, phase: UInt8, xNorm: UInt16, yNorm: UInt16, pressure: UInt16 = 0xFFFF, radius: UInt16 = 0) {
            self.contactId = contactId
            self.phase = phase
            self.xNorm = xNorm
            self.yNorm = yNorm
            self.pressure = pressure
            self.radius = radius
        }
    }

    package struct PenEvent: Equatable, Sendable {
        package var flags: UInt8
        package var buttons: UInt8
        package var xNorm: UInt16
        package var yNorm: UInt16
        package var pressure: UInt16
        package var tiltX: Int8
        package var tiltY: Int8
        package var twist: UInt16
        package var displayIdx: UInt16
        package var eventTimeUs: UInt32

        package init(
            flags: UInt8,
            buttons: UInt8 = 0,
            xNorm: UInt16,
            yNorm: UInt16,
            pressure: UInt16,
            tiltX: Int8 = 0,
            tiltY: Int8 = 0,
            twist: UInt16 = 0,
            displayIdx: UInt16 = 0,
            eventTimeUs: UInt32 = 0
        ) {
            self.flags = flags
            self.buttons = buttons
            self.xNorm = xNorm
            self.yNorm = yNorm
            self.pressure = pressure
            self.tiltX = tiltX
            self.tiltY = tiltY
            self.twist = twist
            self.displayIdx = displayIdx
            self.eventTimeUs = eventTimeUs
        }
    }

    package struct ClipboardChunk: Equatable, Sendable {
        package var direction: UInt8
        package var mimeType: UInt8
        package var sequence: UInt32
        package var totalLength: UInt16
        package var chunkOffset: UInt16
        package var payload: Data

        package init(
            direction: UInt8,
            mimeType: UInt8 = 0,
            sequence: UInt32,
            totalLength: UInt16,
            chunkOffset: UInt16 = 0,
            payload: Data
        ) {
            self.direction = direction
            self.mimeType = mimeType
            self.sequence = sequence
            self.totalLength = totalLength
            self.chunkOffset = chunkOffset
            self.payload = payload
        }
    }

    package struct SessionModeMessage: Equatable, Sendable {
        package var mode: SessionInputMode
        package var flags: UInt8
        package var epoch: UInt16

        package init(mode: SessionInputMode, flags: UInt8 = 0, epoch: UInt16 = 0) {
            self.mode = mode
            self.flags = flags
            self.epoch = epoch
        }
    }
}

// MARK: - Encoders & Decoders (zero-alloc in-place writers + Data conveniences)

package extension Protocol7Wire {
    /// `0x0016 MSG_POINTER` v7 (24 bytes): 18-byte TouchpadReportV2 + `scrollH(i16 LE)` + `eventTimeUs(u32 LE)`.
    @inlinable
    static func writePointerV7(
        sample: TouchpadSample,
        eventTimeMs: UInt32,
        scrollV: Int16? = nil,
        scrollH: Int16 = 0,
        eventTimeUs: UInt32 = 0,
        into out: UnsafeMutableRawBufferPointer
    ) {
        Encoders.writeTouchpadReportV2(sample: sample, eventTimeMs: eventTimeMs, scrollV: scrollV, into: out)
        Encoders.storeLE16(scrollH, into: out, at: 18)
        Encoders.storeLE32(eventTimeUs, into: out, at: 20)
    }

    static func pointerV7Payload(
        sample: TouchpadSample,
        eventTimeMs: UInt32,
        scrollV: Int16? = nil,
        scrollH: Int16 = 0,
        eventTimeUs: UInt32 = 0
    ) -> Data {
        var out = Data(count: ProtocolConstants.pointerPayloadBytesV7)
        out.withUnsafeMutableBytes {
            writePointerV7(sample: sample, eventTimeMs: eventTimeMs, scrollV: scrollV, scrollH: scrollH, eventTimeUs: eventTimeUs, into: $0)
        }
        return out
    }

    /// `0x0019 MSG_KEYBOARD` (10 bytes).
    @inlinable
    static func writeKeyboard(_ event: KeyboardEvent, into out: UnsafeMutableRawBufferPointer) {
        out[0] = event.flags
        storeU16LE(event.hidUsage, into: out, at: 1)
        out[3] = event.modifiers
        storeU16LE(event.keyCode, into: out, at: 4)
        Encoders.storeLE32(event.eventTimeUs, into: out, at: 6)
    }

    static func keyboardPayload(_ event: KeyboardEvent) -> Data {
        var out = Data(count: ProtocolConstants.keyboardPayloadBytes)
        out.withUnsafeMutableBytes { writeKeyboard(event, into: $0) }
        return out
    }

    /// `0x001A MSG_TEXT` (4 + N bytes).
    static func textPayload(_ text: String, flags: UInt8 = 0) -> Data {
        let maxBytes = max(0, ProtocolConstants.udpMaxInnerPayloadBytes - ProtocolConstants.textHeaderBytes)
        let utf8 = Data(text.utf8.prefix(maxBytes))
        var out = Data(count: ProtocolConstants.textHeaderBytes + utf8.count)
        out.withUnsafeMutableBytes { raw in
            raw[0] = flags
            storeU16LE(UInt16(utf8.count), into: raw, at: 1)
            raw[3] = 0
            if !utf8.isEmpty, let base = raw.baseAddress {
                utf8.copyBytes(to: base.advanced(by: 4).assumingMemoryBound(to: UInt8.self), count: utf8.count)
            }
        }
        return out
    }

    /// `0x001B MSG_POINTER_ABS` (16 bytes).
    @inlinable
    static func writePointerAbs(_ event: PointerAbsEvent, into out: UnsafeMutableRawBufferPointer) {
        out[0] = event.buttons
        out[1] = event.flags
        storeU16LE(event.xNorm, into: out, at: 2)
        storeU16LE(event.yNorm, into: out, at: 4)
        Encoders.storeLE16(event.scrollV, into: out, at: 6)
        Encoders.storeLE16(event.scrollH, into: out, at: 8)
        storeU16LE(event.displayIdx, into: out, at: 10)
        Encoders.storeLE32(event.eventTimeUs, into: out, at: 12)
    }

    static func pointerAbsPayload(_ event: PointerAbsEvent) -> Data {
        var out = Data(count: ProtocolConstants.pointerAbsPayloadBytes)
        out.withUnsafeMutableBytes { writePointerAbs(event, into: $0) }
        return out
    }

    /// `0x001C MSG_POINTER_REL` (14 bytes).
    @inlinable
    static func writePointerRel(_ event: PointerRelEvent, into out: UnsafeMutableRawBufferPointer) {
        out[0] = event.buttons
        out[1] = event.flags
        Encoders.storeLE16(event.dx, into: out, at: 2)
        Encoders.storeLE16(event.dy, into: out, at: 4)
        Encoders.storeLE16(event.scrollV, into: out, at: 6)
        Encoders.storeLE16(event.scrollH, into: out, at: 8)
        Encoders.storeLE32(event.eventTimeUs, into: out, at: 10)
    }

    static func pointerRelPayload(_ event: PointerRelEvent) -> Data {
        var out = Data(count: ProtocolConstants.pointerRelPayloadBytes)
        out.withUnsafeMutableBytes { writePointerRel(event, into: $0) }
        return out
    }

    /// `0x001D MSG_TOUCH` (4 + 14*N bytes).
    static func touchPayload(contacts: [TouchContact], flags: UInt8 = 0, displayIdx: UInt16 = 0) -> Data {
        let clamped = Array(contacts.prefix(10))
        var out = Data(count: ProtocolConstants.touchHeaderBytes + clamped.count * ProtocolConstants.touchContactBytes)
        out.withUnsafeMutableBytes { raw in
            raw[0] = UInt8(clamped.count)
            raw[1] = flags
            storeU16LE(displayIdx, into: raw, at: 2)
            for (idx, contact) in clamped.enumerated() {
                let off = ProtocolConstants.touchHeaderBytes + idx * ProtocolConstants.touchContactBytes
                Encoders.storeLE32(contact.contactId, into: raw, at: off)
                raw[off + 4] = contact.phase
                raw[off + 5] = 0
                storeU16LE(contact.xNorm, into: raw, at: off + 6)
                storeU16LE(contact.yNorm, into: raw, at: off + 8)
                storeU16LE(contact.pressure, into: raw, at: off + 10)
                storeU16LE(contact.radius, into: raw, at: off + 12)
            }
        }
        return out
    }

    /// `0x001E MSG_PEN` (18 bytes).
    @inlinable
    static func writePen(_ event: PenEvent, into out: UnsafeMutableRawBufferPointer) {
        out[0] = event.flags
        out[1] = event.buttons
        storeU16LE(event.xNorm, into: out, at: 2)
        storeU16LE(event.yNorm, into: out, at: 4)
        storeU16LE(event.pressure, into: out, at: 6)
        out[8] = UInt8(bitPattern: event.tiltX)
        out[9] = UInt8(bitPattern: event.tiltY)
        storeU16LE(event.twist, into: out, at: 10)
        storeU16LE(event.displayIdx, into: out, at: 12)
        Encoders.storeLE32(event.eventTimeUs, into: out, at: 14)
    }

    static func penPayload(_ event: PenEvent) -> Data {
        var out = Data(count: ProtocolConstants.penPayloadBytes)
        out.withUnsafeMutableBytes { writePen(event, into: $0) }
        return out
    }

    /// `0x001F MSG_CLIPBOARD` (10 + N bytes).
    static func clipboardPayload(_ chunk: ClipboardChunk) -> Data {
        let maxBytes = max(0, ProtocolConstants.udpMaxInnerPayloadBytes - ProtocolConstants.clipboardHeaderBytes)
        let body = chunk.payload.prefix(maxBytes)
        var out = Data(count: ProtocolConstants.clipboardHeaderBytes + body.count)
        out.withUnsafeMutableBytes { raw in
            raw[0] = chunk.direction
            raw[1] = chunk.mimeType
            Encoders.storeLE32(chunk.sequence, into: raw, at: 2)
            storeU16LE(chunk.totalLength, into: raw, at: 6)
            storeU16LE(chunk.chunkOffset, into: raw, at: 8)
            if !body.isEmpty, let base = raw.baseAddress {
                body.copyBytes(to: base.advanced(by: 10).assumingMemoryBound(to: UInt8.self), count: body.count)
            }
        }
        return out
    }

    /// `0x0020 MSG_SESSION_MODE` (8 bytes).
    @inlinable
    static func writeSessionMode(_ msg: SessionModeMessage, into out: UnsafeMutableRawBufferPointer) {
        out[0] = msg.mode.rawValue
        out[1] = msg.flags
        storeU16LE(msg.epoch, into: out, at: 2)
        Encoders.storeLE32(0, into: out, at: 4)
    }

    static func sessionModePayload(_ msg: SessionModeMessage) -> Data {
        var out = Data(count: ProtocolConstants.sessionModePayloadBytes)
        out.withUnsafeMutableBytes { writeSessionMode(msg, into: $0) }
        return out
    }

    // MARK: - Decoders

    static func parseSessionMode(_ payload: Data) -> SessionModeMessage? {
        guard payload.count >= ProtocolConstants.sessionModePayloadBytes,
              let mode = SessionInputMode(rawValue: payload[payload.startIndex]) else { return nil }
        let base = payload.startIndex
        let flags = payload[base + 1]
        let epoch = UInt16(payload[base + 2]) | (UInt16(payload[base + 3]) << 8)
        return SessionModeMessage(mode: mode, flags: flags, epoch: epoch)
    }

    static func parseClipboard(_ payload: Data) -> ClipboardChunk? {
        guard payload.count >= ProtocolConstants.clipboardHeaderBytes else { return nil }
        let base = payload.startIndex
        let direction = payload[base]
        let mimeType = payload[base + 1]
        let seq = UInt32(payload[base + 2]) | (UInt32(payload[base + 3]) << 8)
            | (UInt32(payload[base + 4]) << 16) | (UInt32(payload[base + 5]) << 24)
        let totalLen = UInt16(payload[base + 6]) | (UInt16(payload[base + 7]) << 8)
        let offset = UInt16(payload[base + 8]) | (UInt16(payload[base + 9]) << 8)
        let body = payload.subdata(in: (base + 10) ..< payload.endIndex)
        return ClipboardChunk(
            direction: direction,
            mimeType: mimeType,
            sequence: seq,
            totalLength: totalLen,
            chunkOffset: offset,
            payload: body
        )
    }

    @inlinable
    static func storeU16LE(_ value: UInt16, into out: UnsafeMutableRawBufferPointer, at offset: Int) {
        out[offset] = UInt8(truncatingIfNeeded: value)
        out[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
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
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name.lowercased(), $0) }
        })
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
