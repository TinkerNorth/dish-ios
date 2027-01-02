// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

/// Pins every Protocol 7 wire encoder & cursor decoder against the 11 binding
/// cross-fleet golden hex vectors (`satellite/src/core/types.h` & errata §1.5.A).
final class Protocol7GoldenVectorsTests: XCTestCase {

    private func framed(type: UInt16, payload: Data) -> [UInt8] {
        var bytes: [UInt8] = [
            UInt8(type >> 8),
            UInt8(type & 0xFF),
            UInt8(payload.count >> 8),
            UInt8(payload.count & 0xFF)
        ]
        bytes.append(contentsOf: payload)
        return bytes
    }

    func testGoldenVectorKeyboardAndText() {
        let kbd = Protocol7Wire.keyboardPayload(Protocol7Wire.KeyboardEvent(
            hidUsage: 0x0006,
            flags: ProtocolConstants.keyboardFlagDown,
            modifiers: ProtocolConstants.satModCtrl,
            seq: 42,
            eventTimeUs: 0x0102_0304
        ))
        XCTAssertEqual(
            framed(type: ProtocolConstants.msgKeyboard, payload: kbd),
            [0x00, 0x19, 0x00, 0x0A, 0x06, 0x00, 0x01, 0x01, 0x2A, 0x00, 0x04, 0x03, 0x02, 0x01]
        )

        let text = Protocol7Wire.textPayload("Hi", seq: 7)
        XCTAssertEqual(
            framed(type: ProtocolConstants.msgText, payload: text),
            [0x00, 0x1A, 0x00, 0x06, 0x07, 0x00, 0x02, 0x00, 0x48, 0x69]
        )
    }

    func testGoldenVectorPointerAbsAndRel() {
        let abs = Protocol7Wire.pointerAbsPayload(Protocol7Wire.PointerAbsEvent(
            xNorm: 0x8000,
            yNorm: 0x4000,
            buttons: ProtocolConstants.pointerButtonLeft,
            flags: 0x07,
            wheelV: -120,
            wheelH: 60,
            seq: 5,
            eventTimeUs: 100_000
        ))
        XCTAssertEqual(
            framed(type: ProtocolConstants.msgPointerAbs, payload: abs),
            [
                0x00, 0x1B, 0x00, 0x10,
                0x00, 0x80, 0x00, 0x40, 0x01, 0x07, 0x88, 0xFF,
                0x3C, 0x00, 0x05, 0x00, 0xA0, 0x86, 0x01, 0x00
            ]
        )

        let rel = Protocol7Wire.pointerRelPayload(Protocol7Wire.PointerRelEvent(
            dx: -15,
            dy: 24,
            buttons: ProtocolConstants.pointerButtonRight,
            flags: 0x03,
            wheelV: 120,
            wheelH: -60,
            eventTimeUs: 1_000_000
        ))
        XCTAssertEqual(
            framed(type: ProtocolConstants.msgPointerRel, payload: rel),
            [
                0x00, 0x1C, 0x00, 0x0E,
                0xF1, 0xFF, 0x18, 0x00, 0x02, 0x03, 0x78, 0x00,
                0xC4, 0xFF, 0x40, 0x42, 0x0F, 0x00
            ]
        )
    }

    func testGoldenVectorTouchAndPen() {
        let touch = Protocol7Wire.touchPayload(contacts: [
            Protocol7Wire.TouchContact(
                pointerId: 1,
                eventType: 1,
                rotationDeg: 0xFF,
                xNorm: 0x4000,
                yNorm: 0x8000,
                pressure: 0xFFFF,
                contactRadius: 20
            )
        ])
        XCTAssertEqual(
            framed(type: ProtocolConstants.msgTouch, payload: touch),
            [
                0x00, 0x1D, 0x00, 0x12,
                0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
                0x01, 0xFF, 0x00, 0x40, 0x00, 0x80, 0xFF, 0xFF, 0x14, 0x00
            ]
        )

        let pen = Protocol7Wire.penPayload(Protocol7Wire.PenEvent(
            eventType: 2,
            toolAndButtons: 0x11,
            xNorm: 0x2000,
            yNorm: 0x6000,
            pressure: 0x8000,
            tiltXDeg: -30,
            tiltYDeg: 45,
            rotationDeg: 180,
            eventTimeUs: 1000
        ))
        XCTAssertEqual(
            framed(type: ProtocolConstants.msgPen, payload: pen),
            [
                0x00, 0x1E, 0x00, 0x12,
                0x02, 0x11, 0x00, 0x20, 0x00, 0x60, 0x00, 0x80,
                0xE2, 0xFF, 0x2D, 0x00, 0xB4, 0x00, 0xE8, 0x03, 0x00, 0x00
            ]
        )
    }

    func testGoldenVectorClipboardAndSessionMode() {
        let clip = Protocol7Wire.clipboardPayload(Protocol7Wire.ClipboardChunk(
            transferId: 0x1122_3344,
            chunkIdx: 0,
            chunkTotal: 1,
            flags: 0,
            mimeType: 0,
            payload: Data("OK".utf8)
        ))
        XCTAssertEqual(
            framed(type: ProtocolConstants.msgClipboard, payload: clip),
            [0x00, 0x1F, 0x00, 0x0C, 0x11, 0x22, 0x33, 0x44, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x4F, 0x4B]
        )

        let mode = Protocol7Wire.sessionModePayload(Protocol7Wire.SessionModeMessage(
            mode: .game,
            reason: ProtocolConstants.sessionModeReasonLaunch,
            flags: 3,
            screenEpoch: 42
        ))
        XCTAssertEqual(
            framed(type: ProtocolConstants.msgSessionMode, payload: mode),
            [0x00, 0x20, 0x00, 0x08, 0x01, 0x02, 0x00, 0x03, 0x00, 0x00, 0x00, 0x2A]
        )
    }

    func testGoldenVectorCursorPositionStandardAndShapePackets() throws {
        let posBytes = Data([0x07, 0x01, 0x00, 0x03, 0x03, 0xC0, 0x02, 0x1C, 0x00, 0x00, 0x00, 0x00])
        let pos = try XCTUnwrap(posBytes.withUnsafeBytes { ScreenWire.parseCursor($0) })
        XCTAssertTrue(pos.isVisible)
        XCTAssertEqual(pos.shapeGen, 3)
        XCTAssertEqual(pos.x, 960)
        XCTAssertEqual(pos.y, 540)
        XCTAssertNil(pos.shapeChunk)
        XCTAssertNil(pos.standardShapeId)

        let stdBytes = Data([0x07, 0x05, 0x00, 0x04, 0xFF, 0xF6, 0x00, 0x14, 0x00, 0x04, 0x00, 0x08, 0x02])
        let std = try XCTUnwrap(stdBytes.withUnsafeBytes { ScreenWire.parseCursor($0) })
        XCTAssertTrue(std.hasStandardShape)
        XCTAssertEqual(std.shapeGen, 4)
        XCTAssertEqual(std.x, -10)
        XCTAssertEqual(std.y, 20)
        XCTAssertEqual(std.hotspotX, 4)
        XCTAssertEqual(std.hotspotY, 8)
        XCTAssertEqual(std.standardShapeId, 2)

        let shapeBytes = Data([
            0x07, 0x03, 0x00, 0x05, 0x00, 0x64, 0x00, 0xC8, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x01, 0x00, 0x01, 0x00, 0x01, 0x4F, 0xE3, 0xFF, 0xFF
        ])
        let shape = try XCTUnwrap(shapeBytes.withUnsafeBytes { ScreenWire.parseCursor($0) })
        XCTAssertTrue(shape.hasShape)
        XCTAssertEqual(shape.shapeGen, 5)
        XCTAssertEqual(shape.x, 100)
        XCTAssertEqual(shape.y, 200)
        XCTAssertEqual(shape.shapeChunk?.width, 1)
        XCTAssertEqual(shape.shapeChunk?.height, 1)
        XCTAssertEqual(shape.shapeChunk?.bytes, Data([0x4F, 0xE3, 0xFF, 0xFF]))
    }

    func testSessionInputModeRawValuesAndSatelliteModifierMapping() {
        XCTAssertEqual(SessionInputMode.desktop.rawValue, 0)
        XCTAssertEqual(SessionInputMode.game.rawValue, 1)

        // Moonlight: 0x01 Shift, 0x02 Ctrl, 0x04 Alt, 0x08 Meta
        // Satellite: 0x01 Ctrl, 0x02 Shift, 0x04 Alt, 0x08 Meta
        XCTAssertEqual(Protocol7Wire.satelliteModifiers(fromMoonlightMask: HidToWin32Vk.modifierShift), ProtocolConstants.satModShift)
        XCTAssertEqual(Protocol7Wire.satelliteModifiers(fromMoonlightMask: HidToWin32Vk.modifierControl), ProtocolConstants.satModCtrl)
        XCTAssertEqual(Protocol7Wire.satelliteModifiers(fromMoonlightMask: HidToWin32Vk.modifierAlt), ProtocolConstants.satModAlt)
        XCTAssertEqual(Protocol7Wire.satelliteModifiers(fromMoonlightMask: HidToWin32Vk.modifierMeta), ProtocolConstants.satModMeta)
        XCTAssertEqual(
            Protocol7Wire.satelliteModifiers(fromMoonlightMask: HidToWin32Vk.modifierShift | HidToWin32Vk.modifierAlt),
            ProtocolConstants.satModShift | ProtocolConstants.satModAlt
        )
    }

    func testQrUriDuplicateQueryKeysKeepLastValueWithoutCrashing() throws {
        let raw = "dish://pair?host=10.0.0.1&host=10.0.0.2&port=9443&pin=111111&pin=222222&fp=aa&fp=bb"
        let parsed = try XCTUnwrap(Protocol7QrUri.parse(raw))
        XCTAssertEqual(parsed.host, "10.0.0.2")
        XCTAssertEqual(parsed.port, 9443)
        XCTAssertEqual(parsed.pin, "222222")
        XCTAssertEqual(parsed.certFingerprint, "bb")
    }
}
