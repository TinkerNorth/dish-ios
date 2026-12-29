// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

/// Verifies D-97..D-102 pure-core primitives: SIMD GF(2^8) RS recovery,
/// Protocol 7 collision-free opcodes (`0x0016` 24 B, `0x0019`–`0x0020`, `0x07`
/// standard cursor), Game/Desktop modes, Quick Settings, and diagnostics.
final class D97ToD102CoreTests: XCTestCase {

    // MARK: - SIMD GF(2^8) & Zero-Alloc RS Recovery

    func testSimdGf256MulAddAndScaleMatchReferenceAcrossSizes() {
        let sizes = [1, 7, 15, 16, 17, 63, 64, 65, 255, 1392]
        let coeffs: [UInt8] = [0, 1, 2, 0x53, 0xA7, 0xFF]
        for size in sizes {
            let src: [UInt8] = (0 ..< size).map { UInt8(($0 * 73 + 19) & 0xFF) }
            for coeff in coeffs {
                var dstSimd = [UInt8](repeating: 0x5A, count: size)
                var dstRef = [UInt8](repeating: 0x5A, count: size)
                src.withUnsafeBufferPointer { sPtr in
                    dstSimd.withUnsafeMutableBufferPointer { dPtr in
                        if let sb = sPtr.baseAddress, let db = dPtr.baseAddress {
                            GF256.mulAdd(coefficient: coeff, source: sb, destination: db, count: size)
                        }
                    }
                }
                for idx in 0 ..< size {
                    dstRef[idx] ^= GF256.mul(coeff, src[idx])
                }
                XCTAssertEqual(dstSimd, dstRef, "mulAdd mismatch size=\(size) coeff=\(coeff)")

                var scaled = src
                scaled.withUnsafeMutableBufferPointer { ptr in
                    if let base = ptr.baseAddress {
                        GF256.scale(by: coeff, destination: base, count: size)
                    }
                }
                let expectedScaled = src.map { GF256.mul(coeff, $0) }
                XCTAssertEqual(scaled, expectedScaled, "scale mismatch size=\(size) coeff=\(coeff)")
            }
        }
    }

    // MARK: - Protocol 7 Wire Encoders & Decoders (Zero Collision with 0x0018)

    func testProtocol7OpcodesAndPointerKeyboardEncoders() {
        XCTAssertEqual(ProtocolConstants.protocolVersion, 8)
        XCTAssertEqual(ProtocolConstants.msgScreenState, 0x0018)
        XCTAssertEqual(ProtocolConstants.msgKeyboard, 0x0019)
        XCTAssertEqual(ProtocolConstants.msgText, 0x001A)
        XCTAssertEqual(ProtocolConstants.msgPointerAbs, 0x001B)
        XCTAssertEqual(ProtocolConstants.msgPointerRel, 0x001C)
        XCTAssertEqual(ProtocolConstants.msgTouch, 0x001D)
        XCTAssertEqual(ProtocolConstants.msgPen, 0x001E)
        XCTAssertEqual(ProtocolConstants.msgClipboard, 0x001F)
        XCTAssertEqual(ProtocolConstants.msgSessionMode, 0x0020)

        let ptrV7 = Protocol7Wire.pointerV7Payload(
            sample: .idle,
            eventTimeMs: 42,
            scrollV: 120,
            scrollH: -60,
            eventTimeUs: 99001
        )
        XCTAssertEqual(ptrV7.count, 24)

        let kbd = Protocol7Wire.keyboardPayload(
            Protocol7Wire.KeyboardEvent(hidUsage: 0x04, flags: 1, modifiers: 0x01, seq: 1, eventTimeUs: 1000)
        )
        XCTAssertEqual(kbd.count, 10)
        XCTAssertEqual(HidToWin32Vk.win32Vk(forHidUsage: 0x04), 0x41)
        XCTAssertEqual(HidToWin32Vk.win32Vk(forHidUsage: 0x29), 0x1B)
        XCTAssertEqual(Protocol7Wire.textPayload("hello", seq: 1).count, 9)
        XCTAssertEqual(
            Protocol7Wire.pointerAbsPayload(Protocol7Wire.PointerAbsEvent(xNorm: 32768, yNorm: 16384, buttons: 1)).count,
            16
        )
        XCTAssertEqual(
            Protocol7Wire.pointerRelPayload(Protocol7Wire.PointerRelEvent(dx: -12, dy: 24, buttons: 2)).count,
            14
        )
    }

    func testProtocol7TouchPenClipboardSessionModeAndQrUri() {
        let touch = Protocol7Wire.touchPayload(contacts: [
            Protocol7Wire.TouchContact(pointerId: 1, eventType: 1, xNorm: 1000, yNorm: 2000),
            Protocol7Wire.TouchContact(pointerId: 2, eventType: 2, xNorm: 3000, yNorm: 4000)
        ])
        XCTAssertEqual(touch.count, 4 + 2 * 14)

        let pen = Protocol7Wire.penPayload(
            Protocol7Wire.PenEvent(eventType: 1, toolAndButtons: 0x11, xNorm: 500, yNorm: 600, pressure: 40000, tiltXDeg: -15, tiltYDeg: 20)
        )
        XCTAssertEqual(pen.count, 18)

        let clipIn = Protocol7Wire.ClipboardChunk(
            transferId: 7,
            chunkIdx: 0,
            chunkTotal: 1,
            flags: 0,
            mimeType: 0,
            payload: Data("paste".utf8)
        )
        XCTAssertEqual(Protocol7Wire.parseClipboard(Protocol7Wire.clipboardPayload(clipIn)), clipIn)

        let modeIn = Protocol7Wire.SessionModeMessage(mode: .desktop, reason: 1, flags: 1, screenEpoch: 9)
        XCTAssertEqual(Protocol7Wire.parseSessionMode(Protocol7Wire.sessionModePayload(modeIn)), modeIn)

        let qr = Protocol7QrUri.parse("dish://pair?host=192.168.1.42&port=9443&pin=123456&mid=pc1&mac=aa-bb-cc-dd-ee-ff")
        XCTAssertEqual(qr?.host, "192.168.1.42")
        XCTAssertEqual(qr?.pin, "123456")
        XCTAssertEqual(qr?.macAddress, "AA:BB:CC:DD:EE:FF")
    }

    func testMediaCursorStandardShapeFastPath13Bytes() {
        var bytes = Data(count: 13)
        bytes[0] = MediaMessageKind.cursor
        bytes[1] = MediaFlags.cursorVisible | MediaFlags.cursorStandardShape
        bytes[3] = 2 // shapeGen = 2 BE
        bytes[5] = 0x64 // x = 100 BE
        bytes[7] = 0xC8 // y = 200 BE
        bytes[9] = 4 // hotX = 4 BE
        bytes[11] = 8 // hotY = 8 BE
        bytes[12] = 2 // standardShapeId = I-beam
        let parsed = bytes.withUnsafeBytes { ScreenWire.parseCursor($0) }
        XCTAssertEqual(parsed?.isVisible, true)
        XCTAssertEqual(parsed?.shapeGen, 2)
        XCTAssertEqual(parsed?.x, 100)
        XCTAssertEqual(parsed?.y, 200)
        XCTAssertEqual(parsed?.hotspotX, 4)
        XCTAssertEqual(parsed?.hotspotY, 8)
        XCTAssertEqual(parsed?.standardShapeId, 2)
        XCTAssertNil(parsed?.shapeChunk)
    }

    // MARK: - Game Mode vs Desktop Mode, Quick Settings & Diagnostics

    func testChordDetectorAndControllerVirtualMouse() {
        var chord = ControllerChordDetector()
        XCTAssertFalse(chord.step(startPressed: true, nowMs: 100).toggleModeTriggered)
        XCTAssertTrue(chord.step(startPressed: true, nowMs: 900).toggleModeTriggered)
        XCTAssertFalse(chord.step(startPressed: false, nowMs: 950).emitShortStartPulse)

        XCTAssertFalse(chord.step(startPressed: true, nowMs: 2000).toggleModeTriggered)
        XCTAssertTrue(chord.step(startPressed: false, nowMs: 2150).emitShortStartPulse)

        var vmouse = ControllerVirtualMouse()
        let report = GamepadReport(buttons: 0x9000, lt: 0, rt: 200, lx: 0, ly: 20000, rx: 32767, ry: 0)
        let out = vmouse.step(report: report, dtSeconds: 0.016)
        XCTAssertGreaterThan(out.dx, 0)
        XCTAssertGreaterThan(out.scrollV, 0)
        XCTAssertEqual(out.buttons & ProtocolConstants.pointerButtonLeft, ProtocolConstants.pointerButtonLeft)
        XCTAssertTrue(out.toggleKeyboard)
    }

    func testQuickSettingsAutoResolutionAndDiagnostics() {
        let autoConfig = StreamQuickSettings.defaults.resolveMoonlightConfig(
            displayWidth: 3840,
            displayHeight: 2160,
            displayMaxFps: 60,
            displaySupportsHdr10: true,
            deviceSupportsAv1: true,
            deviceMaxAudioChannels: 8,
            hostCodecSupport: [.hevcMain10, .av1Main10]
        )
        XCTAssertEqual(autoConfig.width, 3840)
        XCTAssertEqual(autoConfig.videoCodec, .av1)
        XCTAssertTrue(autoConfig.hdr10)
        XCTAssertEqual(autoConfig.audioChannels, 8)
        XCTAssertEqual(autoConfig.audioChannelMask, 0x63F)

        XCTAssertEqual(
            StreamDiagnosticClassifier.classify(StreamDiagnosticInputs(streamStartedSecondsAgo: 3.5, packetsReceived: 0, mediaPort: 9880)),
            .udpPortBlocked(port: 9880)
        )
        XCTAssertEqual(
            StreamDiagnosticClassifier.classify(StreamDiagnosticInputs(packetsReceived: 10, videoBlocked: true)),
            .headlessDisplayOff
        )
        XCTAssertEqual(
            StreamDiagnosticClassifier.classify(StreamDiagnosticInputs(
                packetsReceived: 10,
                lossPercent: 7.5,
                highLossDurationSeconds: 5.5
            )),
            .sustainedPacketLoss(lossPercent: 7.5)
        )
        XCTAssertEqual(
            StreamDiagnosticClassifier.classify(StreamDiagnosticInputs(
                packetsReceived: 10,
                consecutiveDecodeFailures: 3,
                activeCodec: "HEVC"
            )),
            .decoderFallbackToH264(failedCodec: "HEVC")
        )
    }
}
