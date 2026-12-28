// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

final class ScreenCleanApertureTests: XCTestCase {

    func testStrips1088And2176MacroblockPaddingToExactVisibleBounds() {
        let fhd = ScreenCleanAperture.compute(
            cleanX: 0,
            cleanY: 0,
            cleanW: 1920,
            cleanH: 1080,
            codedWidth: 1920,
            codedHeight: 1088
        )
        XCTAssertEqual(fhd.visibleWidth, 1920)
        XCTAssertEqual(fhd.visibleHeight, 1080)
        XCTAssertEqual(fhd.uvOriginX, 0, accuracy: 1e-6)
        XCTAssertEqual(fhd.uvOriginY, 0, accuracy: 1e-6)
        XCTAssertEqual(fhd.uvSizeX, 1.0, accuracy: 1e-6)
        XCTAssertEqual(fhd.uvSizeY, Float(1080.0 / 1088.0), accuracy: 1e-6)

        let uhd = ScreenCleanAperture.compute(
            cleanX: 0,
            cleanY: 0,
            cleanW: 3840,
            cleanH: 2160,
            codedWidth: 3840,
            codedHeight: 2176
        )
        XCTAssertEqual(uhd.visibleWidth, 3840)
        XCTAssertEqual(uhd.visibleHeight, 2160)
        XCTAssertEqual(uhd.uvSizeY, Float(2160.0 / 2176.0), accuracy: 1e-6)
    }

    func testHandlesNonZeroOriginAndInvalidZeroOrNonFiniteCleanRectFallback() {
        let offset = ScreenCleanAperture.compute(
            cleanX: 16,
            cleanY: 8,
            cleanW: 1280,
            cleanH: 720,
            codedWidth: 1312,
            codedHeight: 736
        )
        XCTAssertEqual(offset.visibleWidth, 1280)
        XCTAssertEqual(offset.visibleHeight, 720)
        XCTAssertEqual(offset.uvOriginX, Float(16.0 / 1312.0), accuracy: 1e-6)
        XCTAssertEqual(offset.uvOriginY, Float(8.0 / 736.0), accuracy: 1e-6)

        let zeroFallback = ScreenCleanAperture.compute(
            cleanX: 0,
            cleanY: 0,
            cleanW: 0,
            cleanH: 0,
            codedWidth: 1920,
            codedHeight: 1080
        )
        XCTAssertEqual(zeroFallback.visibleWidth, 1920)
        XCTAssertEqual(zeroFallback.visibleHeight, 1080)
        XCTAssertEqual(zeroFallback.uvSizeX, 1.0, accuracy: 1e-6)
        XCTAssertEqual(zeroFallback.uvSizeY, 1.0, accuracy: 1e-6)

        let nanFallback = ScreenCleanAperture.compute(
            cleanX: .nan,
            cleanY: 0,
            cleanW: 1920,
            cleanH: 1080,
            codedWidth: 1920,
            codedHeight: 1088
        )
        XCTAssertEqual(nanFallback.visibleWidth, 1920)
        XCTAssertEqual(nanFallback.visibleHeight, 1088)
        XCTAssertEqual(nanFallback.uvSizeY, 1.0, accuracy: 1e-6)
    }
}
