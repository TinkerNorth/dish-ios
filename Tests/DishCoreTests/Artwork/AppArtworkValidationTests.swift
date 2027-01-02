// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

/// Complete image container validation tests covering all 6 supported raster
/// formats (PNG, JPEG, WebP, GIF, BMP, ICO) and rejecting truncated, malformed,
/// trailing-byte-spoofed, or non-raster payloads (`X-13`).
final class AppArtworkValidationTests: XCTestCase {
    private static let validPng = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE,
        0x00, 0x00, 0x00, 0x01, 0x49, 0x44, 0x41, 0x54, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
    ])

    func testPngValidatesCompleteChunkStructureAndRejectsTruncation() {
        XCTAssertTrue(AppArtworkValidation.isValidImagePayload(Self.validPng))
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(Data(Self.validPng.prefix(8))), "magic only")
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(Data(Self.validPng.dropLast(1))), "truncated IEND CRC")
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(Data(Self.validPng.prefix(33))), "missing IDAT and IEND")
        let noIdat = Data(Self.validPng.prefix(33)) + Data(Self.validPng.suffix(12))
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(noIdat), "IHDR + IEND without IDAT must be rejected")
        let overflowChunk = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0xFF, 0xFF, 0xFF, 0xFF, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x00
        ])
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(overflowChunk), "u32 overflow chunk length")
    }

    func testJpegValidatesBaselineProgressiveAndRejectsTruncatedOrEmpty() {
        let baseline = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x02, 0xFF, 0xDA, 0x00, 0x02, 0x12, 0xFF, 0x00, 0xFF, 0xD0, 0x34, 0xFF, 0xD9])
        XCTAssertTrue(AppArtworkValidation.isValidImagePayload(baseline))
        let progressive = Data([
            0xFF, 0xD8, 0xFF, 0xDA, 0x00, 0x02, 0x11,
            0xFF, 0xDA, 0x00, 0x02, 0x22,
            0xFF, 0xD9
        ])
        XCTAssertTrue(AppArtworkValidation.isValidImagePayload(progressive))
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(Data([0xFF, 0xD8, 0xFF, 0xE0])), "magic only")
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(Data([0xFF, 0xD8, 0xFF, 0xD9])), "EOI before SOS")
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(Data(baseline.dropLast(1))), "missing EOI byte")
        XCTAssertFalse(
            AppArtworkValidation.isValidImagePayload(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x09, 0x00, 0xFF, 0xD9])),
            "segment length exceeds payload even when trailing bytes are FF D9"
        )
    }

    func testWebPValidatesRiffAndVp8Bounds() {
        let valid = Data([
            0x52, 0x49, 0x46, 0x46, 0x14, 0x00, 0x00, 0x00,
            0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x4C,
            0x08, 0x00, 0x00, 0x00, 1, 2, 3, 4, 5, 6, 7, 8
        ])
        XCTAssertTrue(AppArtworkValidation.isValidImagePayload(valid))
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(Data(valid.dropLast(1))), "truncated riff body")
        XCTAssertFalse(
            AppArtworkValidation.isValidImagePayload(Data([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50])),
            "header-only WebP"
        )
    }

    func testGifWalksFullBlockStreamAndRejectsWeakTrailingSemicolon() {
        let validGif = Data([
            0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
            0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
            0x21, 0xF9, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
            0x02, 0x02, 0x4C, 0x01, 0x00,
            0x3B
        ])
        XCTAssertTrue(AppArtworkValidation.isValidImagePayload(validGif))
        let noImageTrailer = Data([
            0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
            0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
            0x3B
        ])
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(noImageTrailer), "trailer without image descriptor")
        let truncatedWithSpoofedTrailer = Data([
            0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
            0x01, 0x00, 0x01, 0x00, 0x87, 0x00, 0x00,
            0x3B
        ])
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(truncatedWithSpoofedTrailer), "truncated GCT with 0x3B tail")
    }

    func testBmpAndIcoValidateHeaderBoundsAndOverflowSafety() {
        let validBmp = Data([
            0x42, 0x4D, 0x1A, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x1A, 0x00, 0x00, 0x00, 0x0C, 0x00, 0x00, 0x00,
            0x01, 0x00, 0x01, 0x00, 0x01, 0x00, 0x18, 0x00
        ])
        XCTAssertTrue(AppArtworkValidation.isValidImagePayload(validBmp))
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(Data(validBmp.dropLast(1))), "truncated BMP")

        let validIco = Data([
            0x00, 0x00, 0x01, 0x00, 0x01, 0x00,
            0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x20, 0x00,
            0x04, 0x00, 0x00, 0x00, 0x16, 0x00, 0x00, 0x00,
            0xDE, 0xAD, 0xBE, 0xEF
        ])
        XCTAssertTrue(AppArtworkValidation.isValidImagePayload(validIco))
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(Data(validIco.dropLast(1))), "truncated ICO payload")
        let overflowIco = Data([
            0x00, 0x00, 0x01, 0x00, 0x01, 0x00,
            0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x20, 0x00,
            0xFF, 0xFF, 0xFF, 0xFF, 0x16, 0x00, 0x00, 0x00
        ])
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(overflowIco), "overflow ICO entry size")
    }
}
