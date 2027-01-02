// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// The up-direction streams: each encodes its payload straight into the
/// send's stack buffer through `sendEncrypted`, so no stream builds a `Data`.
/// Called on the bound pad's handler queue, one `sendto` per event.
extension SatelliteClient {

    func sendReport(controllerIndex: Int, report: GamepadReport) {
        let settled = settledProtocolVersion
        let payloadCount = ProtocolConstants.inputPayloadBytes(settledVersion: settled)
        sendEncrypted(msgType: ProtocolConstants.msgInput, payloadCount: payloadCount) { out in
            Encoders.writeInputPayload(
                controllerIndex: UInt8(truncatingIfNeeded: controllerIndex),
                report: report,
                settledVersion: settled,
                into: out
            )
        }
    }

    func sendMotion(controllerIndex: Int, sample: MotionSample, timestampDeltaUs: UInt32) {
        sendEncrypted(msgType: ProtocolConstants.msgMotion, payloadCount: ProtocolConstants.motionPayloadBytes) { out in
            Encoders.writeMotionPayload(
                controllerIndex: UInt8(truncatingIfNeeded: controllerIndex),
                sample: sample,
                timestampDeltaUs: timestampDeltaUs,
                into: out
            )
        }
    }

    /// MSG_BATTERY 0x000B. `level` is 0...100, or
    /// `ProtocolConstants.batteryLevelUnknown` for a status-only reading.
    func sendBattery(controllerIndex: Int, level: UInt8, status: BatteryStatus) {
        sendEncrypted(msgType: ProtocolConstants.msgBattery, payloadCount: ProtocolConstants.batteryPayloadBytes) { out in
            Encoders.writeBatteryPayload(
                controllerIndex: UInt8(truncatingIfNeeded: controllerIndex),
                level: level,
                status: status,
                into: out
            )
        }
    }

    /// MSG_TOUCHPAD 0x000C in the shape the settled version decodes: the
    /// 19-byte POINTER frame from version 2, the 16-byte frame on version 1,
    /// which drops anything longer.
    func sendTouchpad(controllerIndex: Int, sample: TouchpadSample, eventTimeMs: UInt32) {
        let index = UInt8(truncatingIfNeeded: controllerIndex)
        if ProtocolConstants.settledSpeaksV2(settledProtocolVersion) {
            sendEncrypted(msgType: ProtocolConstants.msgTouchpad, payloadCount: 1 + ProtocolConstants.pointerPayloadBytes) { out in
                Encoders.writePointerPayload(controllerIndex: index, sample: sample, eventTimeMs: eventTimeMs, into: out)
            }
        } else {
            sendEncrypted(msgType: ProtocolConstants.msgTouchpad, payloadCount: 1 + ProtocolConstants.touchpadPayloadBytes) { out in
                Encoders.writeTouchpadPayload(controllerIndex: index, sample: sample, eventTimeMs: eventTimeMs, into: out)
            }
        }
    }

    /// MSG_POINTER 0x0016 (protocol 5: 18 B; protocol 7: 24 B with scrollH + eventTimeUs):
    /// session-scoped pointer gated on `mouseControlGranted`.
    func sendPointer(sample: TouchpadSample, eventTimeMs: UInt32, scrollH: Int16 = 0, eventTimeUs: UInt32 = 0) {
        let settled = settledProtocolVersion
        guard ProtocolConstants.settledSpeaksV5(settled), mouseControlGranted.load(ordering: .acquiring) else { return }
        if ProtocolConstants.settledSpeaksV7(settled) {
            sendEncrypted(msgType: ProtocolConstants.msgPointer, payloadCount: ProtocolConstants.pointerPayloadBytesV7) { out in
                Protocol7Wire.writePointerV7(
                    sample: sample,
                    eventTimeMs: eventTimeMs,
                    scrollH: scrollH,
                    eventTimeUs: eventTimeUs,
                    into: out
                )
            }
        } else {
            sendEncrypted(msgType: ProtocolConstants.msgPointer, payloadCount: ProtocolConstants.pointerPayloadBytes) { out in
                Encoders.writeSessionPointerPayload(sample: sample, eventTimeMs: eventTimeMs, into: out)
            }
        }
    }

    /// Protocol 7 `0x0019 MSG_KEYBOARD` (10 B, lock-free via `txRing`).
    func sendKeyboard(_ event: Protocol7Wire.KeyboardEvent) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion) else { return }
        var outgoing = event
        if outgoing.seq == 0 {
            outgoing.seq = UInt16(truncatingIfNeeded: keyboardSeq.wrappingAdd(1, ordering: .relaxed).newValue)
        }
        sendEncrypted(msgType: ProtocolConstants.msgKeyboard, payloadCount: ProtocolConstants.keyboardPayloadBytes) { out in
            Protocol7Wire.writeKeyboard(outgoing, into: out)
        }
    }

    /// Protocol 7 `0x001A MSG_TEXT` (4 + N B, chunked to <= 256 UTF-8 B, zero-alloc via stack buffer).
    func sendText(_ text: String) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion), !text.isEmpty else { return }
        let scalars = text.unicodeScalars
        var cursor = scalars.startIndex
        withUnsafeTemporaryAllocation(byteCount: ProtocolConstants.textMaxUtf8Bytes, alignment: 1) { scratch in
            guard let scratchBase = scratch.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            while cursor < scalars.endIndex {
                let chunkLen = Self.fillUtf8ScalarChunk(scalars: scalars, cursor: &cursor, into: scratchBase)
                guard chunkLen > 0 else { break }
                let seq = UInt16(truncatingIfNeeded: textSeq.wrappingAdd(1, ordering: .relaxed).newValue)
                let slice = UnsafeRawBufferPointer(start: scratchBase, count: chunkLen)
                sendEncrypted(
                    msgType: ProtocolConstants.msgText,
                    payloadCount: ProtocolConstants.textHeaderBytes + chunkLen
                ) { out in
                    Protocol7Wire.writeText(seq: seq, utf8: slice, into: out)
                }
            }
        }
    }

    /// Protocol 7 `0x001B MSG_POINTER_ABS` (16 B, lock-free via `txRing`).
    func sendPointerAbs(_ event: Protocol7Wire.PointerAbsEvent) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion) else { return }
        var outgoing = event
        if outgoing.seq == 0 {
            outgoing.seq = UInt16(truncatingIfNeeded: pointerAbsSeq.wrappingAdd(1, ordering: .relaxed).newValue)
        }
        sendEncrypted(msgType: ProtocolConstants.msgPointerAbs, payloadCount: ProtocolConstants.pointerAbsPayloadBytes) { out in
            Protocol7Wire.writePointerAbs(outgoing, into: out)
        }
    }

    /// Protocol 7 `0x001C MSG_POINTER_REL` (14 B, lock-free via `txRing`).
    func sendPointerRel(_ event: Protocol7Wire.PointerRelEvent) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion) else { return }
        sendEncrypted(msgType: ProtocolConstants.msgPointerRel, payloadCount: ProtocolConstants.pointerRelPayloadBytes) { out in
            Protocol7Wire.writePointerRel(event, into: out)
        }
    }

    /// Protocol 7 `0x001D MSG_TOUCH` (4 + 14*N B, zero-allocation stack write via `txRing`).
    func sendTouch(contacts: UnsafeBufferPointer<Protocol7Wire.TouchContact>, flags: UInt8 = 0) {
        let count = min(contacts.count, ProtocolConstants.touchMaxContacts)
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion), count > 0 else { return }
        let payloadCount = ProtocolConstants.touchHeaderBytes + count * ProtocolConstants.touchContactBytes
        sendEncrypted(msgType: ProtocolConstants.msgTouch, payloadCount: payloadCount) { out in
            Protocol7Wire.writeTouch(contacts: contacts, flags: flags, into: out)
        }
    }

    /// Convenience `[TouchContact]` overload delegating to the zero-alloc buffer writer.
    func sendTouch(contacts: [Protocol7Wire.TouchContact], flags: UInt8 = 0) {
        contacts.withUnsafeBufferPointer { buf in
            sendTouch(contacts: buf, flags: flags)
        }
    }

    /// Protocol 7 `0x001E MSG_PEN` (18 B, lock-free via `txRing`).
    func sendPen(_ event: Protocol7Wire.PenEvent) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion) else { return }
        sendEncrypted(msgType: ProtocolConstants.msgPen, payloadCount: ProtocolConstants.penPayloadBytes) { out in
            Protocol7Wire.writePen(event, into: out)
        }
    }

    /// Protocol 7 `0x001F MSG_CLIPBOARD` (10 + N B, zero-allocation in-place write via `txRing`).
    func sendClipboard(_ chunk: Protocol7Wire.ClipboardChunk) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion) else { return }
        let maxLen = min(
            ProtocolConstants.clipboardMaxChunkBytes,
            max(0, ProtocolConstants.udpMaxInnerPayloadBytes - ProtocolConstants.clipboardHeaderBytes)
        )
        let bodyLen = min(chunk.payload.count, maxLen)
        let payloadCount = ProtocolConstants.clipboardHeaderBytes + bodyLen
        chunk.payload.withUnsafeBytes { src in
            let slice = UnsafeRawBufferPointer(rebasing: src.prefix(bodyLen))
            sendEncrypted(msgType: ProtocolConstants.msgClipboard, payloadCount: payloadCount) { out in
                Protocol7Wire.writeClipboard(
                    transferId: chunk.transferId,
                    chunkIdx: chunk.chunkIdx,
                    chunkTotal: chunk.chunkTotal,
                    flags: chunk.flags,
                    mimeType: chunk.mimeType,
                    payload: slice,
                    into: out
                )
            }
        }
    }

    /// Protocol 7 `0x0020 MSG_SESSION_MODE` (8 B, lock-free via `txRing`).
    func sendSessionMode(_ msg: Protocol7Wire.SessionModeMessage) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion) else { return }
        sendEncrypted(msgType: ProtocolConstants.msgSessionMode, payloadCount: ProtocolConstants.sessionModePayloadBytes) { out in
            Protocol7Wire.writeSessionMode(msg, into: out)
        }
    }

    private static func fillUtf8ScalarChunk(
        scalars: String.UnicodeScalarView,
        cursor: inout String.UnicodeScalarView.Index,
        into dst: UnsafeMutablePointer<UInt8>
    ) -> Int {
        var written = 0
        while cursor < scalars.endIndex {
            let scalar = scalars[cursor]
            let byteCount = scalar.utf8.count
            if written + byteCount > ProtocolConstants.textMaxUtf8Bytes {
                break
            }
            for byte in scalar.utf8 {
                dst[written] = byte
                written += 1
            }
            cursor = scalars.index(after: cursor)
        }
        return written
    }
}

/// A bound pad's feed sends here, under the controller index the pad holds
/// on this satellite.
extension SatelliteClient: PadSink {
    package func send(_ report: GamepadReport, slot: SlotIndex) {
        sendReport(controllerIndex: slot.value, report: report)
    }

    package func send(_ motion: MotionSample, timestampDeltaUs: UInt32, slot: SlotIndex) {
        sendMotion(controllerIndex: slot.value, sample: motion, timestampDeltaUs: timestampDeltaUs)
    }

    package func send(_ touch: TouchpadSample, eventTimeMs: UInt32, slot: SlotIndex) {
        sendTouchpad(controllerIndex: slot.value, sample: touch, eventTimeMs: eventTimeMs)
    }

    /// A reading that says nothing is not sent: the wire has no "no battery".
    package func send(battery: BatteryReading, slot: SlotIndex) {
        guard let wire = wireBattery(battery) else { return }
        sendBattery(controllerIndex: slot.value, level: wire.level, status: wire.status)
    }

    func counters() -> SessionCounters {
        SessionCounters(
            sent: UInt64(sendCounter),
            received: received.load(ordering: .acquiring),
            dropped: dropped.load(ordering: .acquiring),
            replayGuard: lastRecvCounter.load(ordering: .acquiring)
        )
    }
}
