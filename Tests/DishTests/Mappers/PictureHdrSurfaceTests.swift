// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishSharedUI
import Metal
import QuartzCore
import XCTest
@testable import Dish

/// Verifies HDR10 10-bit P010 pixel format selection, `CAMetalLayer` EDR +
/// `CGColorSpace.itur_2100_PQ` activation, and graceful SDR tone-map fallback.
final class PictureHdrSurfaceTests: XCTestCase {

    func testPictureMetalSurfaceModeSelectsSdrEdrAndToneMapFallback() {
        let sdrMode = PictureMetalSurfaceMode.resolve(
            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            isHdr10Flag: false,
            edrHeadroom: 8.0,
            preferBgr10a2: true
        )
        XCTAssertEqual(sdrMode.layerPixelFormat, .bgra8Unorm)
        XCTAssertFalse(sdrMode.wantsExtendedDynamicRange)
        XCTAssertFalse(sdrMode.usesPqColorSpace)
        XCTAssertFalse(sdrMode.toneMapsHdrToSdr)

        let edrBgr10 = PictureMetalSurfaceMode.resolve(
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            isHdr10Flag: true,
            edrHeadroom: 6.0,
            preferBgr10a2: true
        )
        XCTAssertEqual(edrBgr10.layerPixelFormat, .bgr10a2Unorm)
        XCTAssertTrue(edrBgr10.wantsExtendedDynamicRange)
        XCTAssertTrue(edrBgr10.usesPqColorSpace)
        XCTAssertTrue(edrBgr10.usesTenBitInput)
        XCTAssertFalse(edrBgr10.toneMapsHdrToSdr)

        let edrFp16 = PictureMetalSurfaceMode.resolve(
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            isHdr10Flag: true,
            edrHeadroom: 6.0,
            preferBgr10a2: false
        )
        XCTAssertEqual(edrFp16.layerPixelFormat, .rgba16Float)
        XCTAssertTrue(edrFp16.wantsExtendedDynamicRange)

        let sdrFallback = PictureMetalSurfaceMode.resolve(
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            isHdr10Flag: true,
            edrHeadroom: 1.0,
            preferBgr10a2: true
        )
        XCTAssertEqual(sdrFallback.layerPixelFormat, .bgra8Unorm)
        XCTAssertFalse(sdrFallback.wantsExtendedDynamicRange)
        XCTAssertTrue(sdrFallback.usesTenBitInput)
        XCTAssertTrue(sdrFallback.toneMapsHdrToSdr)
    }

    @MainActor
    func testPictureMetalUIViewAppliesEdrPqForP010AndFallsBackOnSdrDisplay() throws {
        var p010: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            64,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            nil,
            &p010
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let hdrBuffer = try XCTUnwrap(p010)
        var pending: (CVPixelBuffer, Bool)? = (hdrBuffer, true)

        let view = PictureMetalUIView(
            takeLatestPictureFrame: {
                defer { pending = nil }
                return pending
            },
            maxFps: 120,
            active: true
        )
        view.attachedToWindowOverrideForTesting = true
        view.edrHeadroomOverrideForTesting = 4.0
        view.didMoveToWindow()
        XCTAssertEqual(view.metalLayerForTesting?.allowsNextDrawableTimeout, false)
        view.pollFrameForTesting()

        XCTAssertTrue(view.currentSurfaceMode.wantsExtendedDynamicRange)
        XCTAssertTrue(view.currentSurfaceMode.usesPqColorSpace)
        XCTAssertEqual(view.metalLayerForTesting?.wantsExtendedDynamicRangeContent, true)
        XCTAssertEqual(view.metalLayerForTesting?.colorspace?.name, CGColorSpace.itur_2100_PQ)

        pending = (hdrBuffer, true)
        view.edrHeadroomOverrideForTesting = 1.0
        view.pollFrameForTesting()
        XCTAssertTrue(view.currentSurfaceMode.toneMapsHdrToSdr)
        XCTAssertEqual(view.metalLayerForTesting?.wantsExtendedDynamicRangeContent, false)
        XCTAssertEqual(view.metalLayerForTesting?.pixelFormat, .bgra8Unorm)

        view.updateDisplayRate(maxFps: 120, active: false)
        XCTAssertEqual(view.currentSurfaceMode, .sdr)
    }
}
