// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernel
import XCTest

final class TouchAndViewportReducerTests: XCTestCase {

    func testViewportCoordinateMapperRoundTripsWithinHalfPixelAndClampsPan() {
        var mapper = ViewportCoordinateMapper()
        mapper.setZoom(2.5)
        mapper.setPan(panX: 10.0, panY: -10.0)
        XCTAssertEqual(mapper.panX, 1.5, accuracy: 1e-6)
        XCTAssertEqual(mapper.panY, -1.5, accuracy: 1e-6)

        mapper.setPan(panX: 0.4, panY: -0.3)
        let screen = mapper.videoToScreen(
            normX: 0.35,
            normY: 0.62,
            viewWidth: 1179,
            viewHeight: 2556,
            videoWidth: 1920,
            videoHeight: 1080
        )
        let back = mapper.screenToVideo(
            screenX: screen.x,
            screenY: screen.y,
            viewWidth: 1179,
            viewHeight: 2556,
            videoWidth: 1920,
            videoHeight: 1080
        )
        XCTAssertEqual(back.x * 1920.0, 0.35 * 1920.0, accuracy: 0.5)
        XCTAssertEqual(back.y * 1080.0, 0.62 * 1080.0, accuracy: 0.5)

        mapper.reset()
        XCTAssertFalse(mapper.isZoomed)
        XCTAssertEqual(mapper.metalUniform().zoom, 1.0, accuracy: 1e-6)
    }

    func testViewportPinchKeepsFocalPointStationaryOnBothXAndYAxes() {
        var mapper = ViewportCoordinateMapper()
        let anchorX = 0.25
        let anchorY = 0.20
        let before = mapper.screenToVideo(
            screenX: anchorX * 1920,
            screenY: anchorY * 1080,
            viewWidth: 1920,
            viewHeight: 1080,
            videoWidth: 1920,
            videoHeight: 1080
        )
        mapper.applyPinch(
            scaleFactor: 2.0,
            anchorViewX: anchorX,
            anchorViewY: anchorY,
            viewWidth: 1920,
            viewHeight: 1080,
            videoWidth: 1920,
            videoHeight: 1080
        )
        let after = mapper.screenToVideo(
            screenX: anchorX * 1920,
            screenY: anchorY * 1080,
            viewWidth: 1920,
            viewHeight: 1080,
            videoWidth: 1920,
            videoHeight: 1080
        )
        XCTAssertEqual(after.x, before.x, accuracy: 1e-5, "Pinch focal point must remain stationary on X")
        XCTAssertEqual(after.y, before.y, accuracy: 1e-5, "Pinch focal point must remain stationary on Y")
    }

    func testTetheredStickZeroJumpTouchdownTetherPullAndRimHysteresis() {
        var stick = TetheredStickState(floating: true, radius: 50)
        let start = stick.begin(posX: 120, posY: 140, boundsW: 300, boundsH: 300)
        XCTAssertEqual(start.axisX, 0, accuracy: 1e-6)
        XCTAssertEqual(start.axisY, 0, accuracy: 1e-6)
        XCTAssertEqual(start.centerX, 120, accuracy: 1e-6)

        let deadzoneExit = stick.move(posX: 130, posY: 140, boundsW: 300, boundsH: 300)
        XCTAssertTrue(deadzoneExit.crossedDeadzoneOut)
        XCTAssertFalse(deadzoneExit.hitRim)

        let pull = stick.move(posX: 210, posY: 140, boundsW: 300, boundsH: 300)
        XCTAssertTrue(pull.hitRim)
        XCTAssertEqual(pull.axisX, 1.0, accuracy: 1e-4)
        XCTAssertGreaterThan(pull.centerX, 120, "Dragging past radius must pull the tethered center")

        let holdAtRim = stick.move(posX: 215, posY: 140, boundsW: 300, boundsH: 300)
        XCTAssertFalse(holdAtRim.hitRim, "Rim edge must not re-fire while held at rim")

        let ended = stick.end(boundsW: 300, boundsH: 300)
        XCTAssertEqual(ended.axisX, 0, accuracy: 1e-6)
        XCTAssertEqual(ended.axisY, 0, accuracy: 1e-6)
    }

    func testStickyModifierReducerThreeStateLifecycleConsumeArmedAndReleaseAll() {
        var reducer = StickyModifierReducer()
        XCTAssertEqual(reducer.toggle(.ctrl), true)
        XCTAssertEqual(reducer.ctrl, .armed)
        XCTAssertEqual(reducer.activeSatelliteMask, 0x01)
        XCTAssertEqual(reducer.activeMoonlightMask, 0x02)

        XCTAssertEqual(reducer.toggle(.shift), true)
        XCTAssertNil(reducer.toggle(.shift))
        XCTAssertEqual(reducer.shift, .locked)
        XCTAssertEqual(reducer.activeSatelliteMask, 0x03)
        XCTAssertEqual(reducer.activeMoonlightMask, 0x03)

        let consumed = reducer.consumeArmed()
        XCTAssertEqual(consumed, [.ctrl])
        XCTAssertEqual(reducer.ctrl, .off)
        XCTAssertEqual(reducer.shift, .locked)

        let released = reducer.releaseAll()
        XCTAssertEqual(released, [.shift])
        XCTAssertFalse(reducer.hasActiveModifiers)

        let hidC = StickyModifierReducer.asciiToHidUsage("c")
        XCTAssertEqual(hidC?.usage, 0x06)
        XCTAssertEqual(hidC?.needsShift, false)
        let hidUpperA = StickyModifierReducer.asciiToHidUsage("A")
        XCTAssertEqual(hidUpperA?.usage, 0x04)
        XCTAssertEqual(hidUpperA?.needsShift, true)
    }

    func testScreenMouseTouchEngineTrackpadTapAndPinch() {
        var engine = ScreenMouseTouchEngine(mode: .trackpad)
        let f1 = ScreenMouseTouchEngine.TouchPoint(id: 1, posX: 100, posY: 100, originX: 100, originY: 100, landedAt: 1.0)
        _ = engine.step(fingers: [f1], lifts: [], timestamp: 1.0, viewWidth: 800, viewHeight: 400, videoWidth: 1920, videoHeight: 1080)
        let lift1 = ScreenMouseTouchEngine.TouchLift(originX: 100, originY: 100, liftedX: 102, liftedY: 101, heldSec: 0.08)
        let tapOut = engine.step(
            fingers: [],
            lifts: [lift1],
            timestamp: 1.08,
            viewWidth: 800,
            viewHeight: 400,
            videoWidth: 1920,
            videoHeight: 1080
        )
        XCTAssertTrue(tapOut.tapLeftClick)

        let pA = ScreenMouseTouchEngine.TouchPoint(id: 2, posX: 300, posY: 200, originX: 300, originY: 200, landedAt: 2.0)
        let pB = ScreenMouseTouchEngine.TouchPoint(id: 3, posX: 500, posY: 200, originX: 500, originY: 200, landedAt: 2.0)
        _ = engine.step(fingers: [pA, pB], lifts: [], timestamp: 2.0, viewWidth: 800, viewHeight: 400, videoWidth: 1920, videoHeight: 1080)
        let pA2 = ScreenMouseTouchEngine.TouchPoint(id: 2, posX: 250, posY: 200, originX: 300, originY: 200, landedAt: 2.0)
        let pB2 = ScreenMouseTouchEngine.TouchPoint(id: 3, posX: 550, posY: 200, originX: 500, originY: 200, landedAt: 2.0)
        let pinchOut = engine.step(
            fingers: [pA2, pB2],
            lifts: [],
            timestamp: 2.05,
            viewWidth: 800,
            viewHeight: 400,
            videoWidth: 1920,
            videoHeight: 1080
        )
        XCTAssertTrue(pinchOut.viewportChanged)
        XCTAssertGreaterThan(engine.viewport.zoom, 1.2)
    }

    func testScreenMouseTouchEngineThreeFingerSummon() {
        var engine = ScreenMouseTouchEngine(mode: .trackpad)
        let t3 = [
            ScreenMouseTouchEngine.TouchPoint(id: 4, posX: 100, posY: 100, originX: 100, originY: 100, landedAt: 3.0),
            ScreenMouseTouchEngine.TouchPoint(id: 5, posX: 150, posY: 100, originX: 150, originY: 100, landedAt: 3.0),
            ScreenMouseTouchEngine.TouchPoint(id: 6, posX: 200, posY: 100, originX: 200, originY: 100, landedAt: 3.0)
        ]
        _ = engine.step(fingers: t3, lifts: [], timestamp: 3.0, viewWidth: 800, viewHeight: 400, videoWidth: 1920, videoHeight: 1080)
        let lift3 = ScreenMouseTouchEngine.TouchLift(originX: 100, originY: 100, liftedX: 101, liftedY: 101, heldSec: 0.09)
        let summonOut = engine.step(
            fingers: [],
            lifts: [lift3],
            timestamp: 3.09,
            viewWidth: 800,
            viewHeight: 400,
            videoWidth: 1920,
            videoHeight: 1080
        )
        XCTAssertTrue(summonOut.summonOverlay)
    }
}
