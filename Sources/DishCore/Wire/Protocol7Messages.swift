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

// MARK: - Modifier Bit Conversion & Zero-Alloc Writers

package extension Protocol7Wire {
    /// Converts Moonlight keyboard modifier mask (`0x01` Shift, `0x02` Ctrl, `0x04` Alt, `0x08` Meta)
    /// into Satellite `MSG_KEYBOARD` modifier mask (`0x01` Ctrl, `0x02` Shift, `0x04` Alt, `0x08` Meta).
    @inlinable
    static func satelliteModifiers(fromMoonlightMask mlMask: UInt8) -> UInt8 {
        var out: UInt8 = 0
        if (mlMask & HidToWin32Vk.modifierControl) != 0 {
            out |= ProtocolConstants.satModCtrl
        }
        if (mlMask & HidToWin32Vk.modifierShift) != 0 {
            out |= ProtocolConstants.satModShift
        }
        if (mlMask & HidToWin32Vk.modifierAlt) != 0 {
            out |= ProtocolConstants.satModAlt
        }
        if (mlMask & HidToWin32Vk.modifierMeta) != 0 {
            out |= ProtocolConstants.satModMeta
        }
        return out
    }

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
        storeU16LE(event.hidUsage, into: out, at: 0)
        out[2] = event.flags
        out[3] = event.modifiers
        storeU16LE(event.seq, into: out, at: 4)
        Encoders.storeLE32(event.eventTimeUs, into: out, at: 6)
    }

    static func keyboardPayload(_ event: KeyboardEvent) -> Data {
        var out = Data(count: ProtocolConstants.keyboardPayloadBytes)
        out.withUnsafeMutableBytes { writeKeyboard(event, into: $0) }
        return out
    }

    /// `0x001A MSG_TEXT` (4 + N bytes, `1 <= N <= 256`, zero-allocation stack writer).
    @inlinable
    @discardableResult
    static func writeText(
        seq: UInt16,
        utf8: UnsafeRawBufferPointer,
        into out: UnsafeMutableRawBufferPointer
    ) -> Int {
        let maxLen = min(
            ProtocolConstants.textMaxUtf8Bytes,
            max(0, out.count - ProtocolConstants.textHeaderBytes)
        )
        let len = min(utf8.count, maxLen)
        storeU16LE(seq, into: out, at: 0)
        storeU16LE(UInt16(truncatingIfNeeded: len), into: out, at: 2)
        if len > 0, let srcBase = utf8.baseAddress, let dstBase = out.baseAddress {
            dstBase.advanced(by: ProtocolConstants.textHeaderBytes).copyMemory(from: srcBase, byteCount: len)
        }
        return ProtocolConstants.textHeaderBytes + len
    }

    static func textPayload(_ text: String, seq: UInt16 = 0) -> Data {
        let utf8Bytes = Array(text.utf8.prefix(ProtocolConstants.textMaxUtf8Bytes))
        var out = Data(count: ProtocolConstants.textHeaderBytes + utf8Bytes.count)
        utf8Bytes.withUnsafeBytes { src in
            out.withUnsafeMutableBytes { dst in
                _ = writeText(seq: seq, utf8: src, into: dst)
            }
        }
        return out
    }

    /// `0x001B MSG_POINTER_ABS` (16 bytes).
    @inlinable
    static func writePointerAbs(_ event: PointerAbsEvent, into out: UnsafeMutableRawBufferPointer) {
        storeU16LE(event.xNorm, into: out, at: 0)
        storeU16LE(event.yNorm, into: out, at: 2)
        out[4] = event.buttons
        out[5] = event.flags
        Encoders.storeLE16(event.wheelV, into: out, at: 6)
        Encoders.storeLE16(event.wheelH, into: out, at: 8)
        storeU16LE(event.seq, into: out, at: 10)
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
        Encoders.storeLE16(event.dx, into: out, at: 0)
        Encoders.storeLE16(event.dy, into: out, at: 2)
        out[4] = event.buttons
        out[5] = event.flags
        Encoders.storeLE16(event.wheelV, into: out, at: 6)
        Encoders.storeLE16(event.wheelH, into: out, at: 8)
        Encoders.storeLE32(event.eventTimeUs, into: out, at: 10)
    }

    static func pointerRelPayload(_ event: PointerRelEvent) -> Data {
        var out = Data(count: ProtocolConstants.pointerRelPayloadBytes)
        out.withUnsafeMutableBytes { writePointerRel(event, into: $0) }
        return out
    }

    /// `0x001D MSG_TOUCH` (4 + 14*N bytes, `1 <= N <= 10`, zero-allocation stack writer).
    @inlinable
    @discardableResult
    static func writeTouch(
        contacts: UnsafeBufferPointer<TouchContact>,
        flags: UInt8 = 0,
        into out: UnsafeMutableRawBufferPointer
    ) -> Int {
        let count = min(contacts.count, ProtocolConstants.touchMaxContacts)
        out[0] = UInt8(count)
        out[1] = flags
        out[2] = 0
        out[3] = 0
        var idx = 0
        while idx < count {
            let contact = contacts[idx]
            let off = ProtocolConstants.touchHeaderBytes + idx * ProtocolConstants.touchContactBytes
            Encoders.storeLE32(contact.pointerId, into: out, at: off)
            out[off + 4] = contact.eventType
            out[off + 5] = contact.rotationDeg
            storeU16LE(contact.xNorm, into: out, at: off + 6)
            storeU16LE(contact.yNorm, into: out, at: off + 8)
            storeU16LE(contact.pressure, into: out, at: off + 10)
            storeU16LE(contact.contactRadius, into: out, at: off + 12)
            idx += 1
        }
        return ProtocolConstants.touchHeaderBytes + count * ProtocolConstants.touchContactBytes
    }

    static func touchPayload(contacts: [TouchContact], flags: UInt8 = 0) -> Data {
        let count = min(contacts.count, ProtocolConstants.touchMaxContacts)
        var out = Data(count: ProtocolConstants.touchHeaderBytes + count * ProtocolConstants.touchContactBytes)
        contacts.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBytes { dst in
                _ = writeTouch(contacts: src, flags: flags, into: dst)
            }
        }
        return out
    }

    /// `0x001E MSG_PEN` (18 bytes).
    @inlinable
    static func writePen(_ event: PenEvent, into out: UnsafeMutableRawBufferPointer) {
        out[0] = event.eventType
        out[1] = event.toolAndButtons
        storeU16LE(event.xNorm, into: out, at: 2)
        storeU16LE(event.yNorm, into: out, at: 4)
        storeU16LE(event.pressure, into: out, at: 6)
        Encoders.storeLE16(event.tiltXDeg, into: out, at: 8)
        Encoders.storeLE16(event.tiltYDeg, into: out, at: 10)
        storeU16LE(event.rotationDeg, into: out, at: 12)
        Encoders.storeLE32(event.eventTimeUs, into: out, at: 14)
    }

    static func penPayload(_ event: PenEvent) -> Data {
        var out = Data(count: ProtocolConstants.penPayloadBytes)
        out.withUnsafeMutableBytes { writePen(event, into: $0) }
        return out
    }

    /// `0x001F MSG_CLIPBOARD` (10 + N bytes, BIG-ENDIAN header, zero-allocation stack writer).
    @inlinable
    @discardableResult
    static func writeClipboard(
        transferId: UInt32,
        chunkIdx: UInt16,
        chunkTotal: UInt16,
        flags: UInt8,
        mimeType: UInt8,
        payload: UnsafeRawBufferPointer,
        into out: UnsafeMutableRawBufferPointer
    ) -> Int {
        let maxLen = min(
            ProtocolConstants.clipboardMaxChunkBytes,
            max(0, out.count - ProtocolConstants.clipboardHeaderBytes)
        )
        let len = min(payload.count, maxLen)
        storeU32BE(transferId, into: out, at: 0)
        storeU16BE(chunkIdx, into: out, at: 4)
        storeU16BE(chunkTotal, into: out, at: 6)
        out[8] = flags
        out[9] = mimeType
        if len > 0, let srcBase = payload.baseAddress, let dstBase = out.baseAddress {
            dstBase.advanced(by: ProtocolConstants.clipboardHeaderBytes).copyMemory(from: srcBase, byteCount: len)
        }
        return ProtocolConstants.clipboardHeaderBytes + len
    }

    static func clipboardPayload(_ chunk: ClipboardChunk) -> Data {
        let maxLen = min(
            ProtocolConstants.clipboardMaxChunkBytes,
            max(0, ProtocolConstants.udpMaxInnerPayloadBytes - ProtocolConstants.clipboardHeaderBytes)
        )
        let bodyLen = min(chunk.payload.count, maxLen)
        var out = Data(count: ProtocolConstants.clipboardHeaderBytes + bodyLen)
        chunk.payload.withUnsafeBytes { src in
            let slice = UnsafeRawBufferPointer(rebasing: src.prefix(bodyLen))
            out.withUnsafeMutableBytes { dst in
                _ = writeClipboard(
                    transferId: chunk.transferId,
                    chunkIdx: chunk.chunkIdx,
                    chunkTotal: chunk.chunkTotal,
                    flags: chunk.flags,
                    mimeType: chunk.mimeType,
                    payload: slice,
                    into: dst
                )
            }
        }
        return out
    }

    /// `0x0020 MSG_SESSION_MODE` (8 bytes, BIG-ENDIAN `flags` & `screenEpoch`).
    @inlinable
    static func writeSessionMode(_ msg: SessionModeMessage, into out: UnsafeMutableRawBufferPointer) {
        out[0] = msg.mode.rawValue
        out[1] = msg.reason
        storeU16BE(msg.flags, into: out, at: 2)
        storeU32BE(msg.screenEpoch, into: out, at: 4)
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
        let reason = payload[base + 1]
        let flags = (UInt16(payload[base + 2]) << 8) | UInt16(payload[base + 3])
        let epoch = (UInt32(payload[base + 4]) << 24)
            | (UInt32(payload[base + 5]) << 16)
            | (UInt32(payload[base + 6]) << 8)
            | UInt32(payload[base + 7])
        return SessionModeMessage(mode: mode, reason: reason, flags: flags, screenEpoch: epoch)
    }

    static func parseClipboard(_ payload: Data) -> ClipboardChunk? {
        guard payload.count >= ProtocolConstants.clipboardHeaderBytes else { return nil }
        let base = payload.startIndex
        let transferId = (UInt32(payload[base]) << 24)
            | (UInt32(payload[base + 1]) << 16)
            | (UInt32(payload[base + 2]) << 8)
            | UInt32(payload[base + 3])
        let chunkIdx = (UInt16(payload[base + 4]) << 8) | UInt16(payload[base + 5])
        let chunkTotal = (UInt16(payload[base + 6]) << 8) | UInt16(payload[base + 7])
        let flags = payload[base + 8]
        let mimeType = payload[base + 9]
        let body = payload.subdata(in: (base + 10) ..< payload.endIndex)
        return ClipboardChunk(
            transferId: transferId,
            chunkIdx: chunkIdx,
            chunkTotal: chunkTotal,
            flags: flags,
            mimeType: mimeType,
            payload: body
        )
    }

    @inlinable
    static func storeU16LE(_ value: UInt16, into out: UnsafeMutableRawBufferPointer, at offset: Int) {
        out[offset] = UInt8(truncatingIfNeeded: value)
        out[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    @inlinable
    static func storeU16BE(_ value: UInt16, into out: UnsafeMutableRawBufferPointer, at offset: Int) {
        out[offset] = UInt8(truncatingIfNeeded: value >> 8)
        out[offset + 1] = UInt8(truncatingIfNeeded: value)
    }

    @inlinable
    static func storeU32BE(_ value: UInt32, into out: UnsafeMutableRawBufferPointer, at offset: Int) {
        out[offset] = UInt8(truncatingIfNeeded: value >> 24)
        out[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
        out[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
        out[offset + 3] = UInt8(truncatingIfNeeded: value)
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
