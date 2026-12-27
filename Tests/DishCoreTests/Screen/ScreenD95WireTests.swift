// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

/// Unit tests for D-95 additive Protocol 6 wire extensions: `VIDEO` `capture10us`
/// (bytes 2..3 BE), `encode10us` (bytes 22..23 BE), `0x04 HDR10` flag, backward
/// compatibility, `FrameStore` propagation, and optional `0x07 CURSOR` framing.
final class ScreenD95WireTests: XCTestCase {

    func testVideoHeaderCaptureEncodeAndHdr10RoundTripAndLegacyCompat() throws {
        let payload = Data(repeating: 0x5A, count: 600)
        let hdrPacket = MediaVideoPacket(
            flags: MediaFlags.videoKeyframe | MediaFlags.videoHdr10,
            capture10us: 0x007B,
            frame: 42,
            refFrame: 0,
            frameBytes: 600,
            dataShards: 1,
            parityShards: 0,
            shard: 0,
            encode10us: 0x01C8,
            sendTimeUs: 1_000_000,
            captureAgeUs: 6000,
            payload: payload
        )
        let encoded = ScreenWire.encodeVideo(hdrPacket)
        XCTAssertEqual(encoded.count, ShardPlan.videoHeaderBytes + payload.count)
        XCTAssertEqual(encoded[1], 0x05)
        XCTAssertEqual(Array(encoded[2 ... 3]), [0x00, 0x7B])
        XCTAssertEqual(Array(encoded[22 ... 23]), [0x01, 0xC8])

        guard case let .video(decoded) = try XCTUnwrap(ScreenWire.parseDownlink(encoded)) else {
            return XCTFail("expected VIDEO packet")
        }
        XCTAssertEqual(decoded, hdrPacket)
        XCTAssertTrue(decoded.isHdr10)
        XCTAssertEqual(decoded.captureUs, 1230)
        XCTAssertEqual(decoded.encodeUs, 4560)

        let legacy = MediaVideoPacket(
            flags: MediaFlags.videoKeyframe,
            frame: 43,
            refFrame: 0,
            frameBytes: 600,
            dataShards: 1,
            parityShards: 0,
            shard: 0,
            sendTimeUs: 1_016_000,
            captureAgeUs: 1500,
            payload: payload
        )
        let legacyBytes = ScreenWire.encodeVideo(legacy)
        XCTAssertEqual(Array(legacyBytes[2 ... 3]), [0x00, 0x00])
        XCTAssertEqual(Array(legacyBytes[22 ... 23]), [0x00, 0x00])
        XCTAssertFalse(legacy.isHdr10)
    }

    func testFrameStorePropagatesHdr10AndWireTimingsAcrossShards() {
        var store = FrameStore()
        let shard0 = MediaVideoPacket(
            flags: MediaFlags.videoKeyframe | MediaFlags.videoHdr10,
            capture10us: 0,
            frame: 1,
            refFrame: 0,
            frameBytes: 1200,
            dataShards: 2,
            parityShards: 0,
            shard: 0,
            encode10us: 0,
            sendTimeUs: 5000,
            captureAgeUs: 2500,
            payload: Data(repeating: 0x11, count: 600)
        )
        let shard1 = MediaVideoPacket(
            flags: MediaFlags.videoKeyframe | MediaFlags.videoHdr10,
            capture10us: 80,
            frame: 1,
            refFrame: 0,
            frameBytes: 1200,
            dataShards: 2,
            parityShards: 0,
            shard: 1,
            encode10us: 120,
            sendTimeUs: 5050,
            captureAgeUs: 2500,
            payload: Data(repeating: 0x22, count: 600)
        )
        XCTAssertEqual(store.ingestVideo(shard0, arrivalUs: 10000), [])
        let assembled = store.ingestVideo(shard1, arrivalUs: 10100)
        XCTAssertEqual(assembled.count, 1)
        XCTAssertTrue(assembled[0].isHdr10)
        XCTAssertEqual(assembled[0].captureUs, 800)
        XCTAssertEqual(assembled[0].encodeUs, 1200)
    }

    func testCursorMessageRoundTripWithAndWithoutShapeChunk() throws {
        let posOnly = MediaCursorPacket(
            flags: MediaFlags.cursorVisible,
            shapeGen: 7,
            x: -42,
            y: 1280,
            hotspotX: 4,
            hotspotY: 6
        )
        let posBytes = ScreenWire.encodeCursor(posOnly)
        XCTAssertEqual(posBytes.count, MediaFlags.cursorHeaderBytes)
        guard case let .cursor(decodedPos) = try XCTUnwrap(ScreenWire.parseDownlink(posBytes)) else {
            return XCTFail("expected CURSOR packet")
        }
        XCTAssertEqual(decodedPos, posOnly)
        XCTAssertTrue(decodedPos.isVisible)
        XCTAssertFalse(decodedPos.hasShape)

        let shape = MediaCursorShapeChunk(width: 32, height: 32, chunkIndex: 0, chunkTotal: 2, bytes: Data([0xDE, 0xAD, 0xBE, 0xEF]))
        let withShape = MediaCursorPacket(
            flags: MediaFlags.cursorVisible | MediaFlags.cursorHasShape,
            shapeGen: 8,
            x: 640,
            y: 360,
            hotspotX: 1,
            hotspotY: 2,
            shapeChunk: shape
        )
        guard case let .cursor(decodedShape) = try XCTUnwrap(ScreenWire.parseDownlink(ScreenWire.encodeCursor(withShape))) else {
            return XCTFail("expected CURSOR shape packet")
        }
        XCTAssertEqual(decodedShape, withShape)
        XCTAssertTrue(decodedShape.hasShape)
    }
}
