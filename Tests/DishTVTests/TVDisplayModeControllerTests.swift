// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import DishCore
import DishEngine
import DishSharedUI
import DishTV
import XCTest
#if os(tvOS)
import UIKit
#endif

@MainActor
final class TVDisplayModeControllerTests: XCTestCase {

    private final class SpyDisplayCriteriaDriver: TVDisplayCriteriaDriver {
        var isDisplayModeSwitchInProgress = false
        var applied: [(refreshRate: Float, formatDescription: CMVideoFormatDescription)] = []
        var clearCount = 0

        func applyCriteria(refreshRate: Float, formatDescription: CMVideoFormatDescription) {
            applied.append((refreshRate: refreshRate, formatDescription: formatDescription))
        }

        func clearCriteria() {
            clearCount += 1
        }
    }

    private func makeTestFormatDescription(width: Int32 = 1920, height: Int32 = 1080) throws -> CMVideoFormatDescription {
        var format: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_HEVC,
            width: width,
            height: height,
            extensions: nil,
            formatDescriptionOut: &format
        )
        XCTAssertEqual(status, noErr)
        return try XCTUnwrap(format)
    }

    func testDeduplicatesIdenticalModeAndAppliesOnChange() throws {
        let controller = TVDisplayModeController()
        let driver = SpyDisplayCriteriaDriver()
        controller.attach(driver: driver)
        let format = try makeTestFormatDescription()

        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: false, formatDescription: format))
        XCTAssertFalse(controller.apply(refreshHz: 60, isHdr10: false, formatDescription: format))
        XCTAssertEqual(driver.applied.count, 1)
        XCTAssertEqual(driver.applied[0].refreshRate, 60)

        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: true, formatDescription: format))
        XCTAssertEqual(driver.applied.count, 2)
        XCTAssertEqual(controller.currentKey, TVDisplayModeKey(refreshHz: 60, isHdr10: true))

        XCTAssertTrue(controller.apply(refreshHz: 120, isHdr10: true, formatDescription: format))
        XCTAssertEqual(driver.applied.count, 3)
        XCTAssertEqual(driver.applied[2].refreshRate, 120)
    }

    func testModeSwitchStateNotificationsAndResetToDefault() throws {
        let controller = TVDisplayModeController()
        let driver = SpyDisplayCriteriaDriver()
        var observed: [Bool] = []
        controller.onModeSwitchStateChanged = { observed.append($0) }
        controller.attach(driver: driver)
        let format = try makeTestFormatDescription()

        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: true, formatDescription: format))
        controller.handleModeSwitchChange(inProgress: true)
        XCTAssertTrue(controller.isModeSwitchInProgress)
        controller.handleModeSwitchChange(inProgress: false)
        XCTAssertFalse(controller.isModeSwitchInProgress)
        XCTAssertEqual(observed, [true, false])

        let clearsBeforeReset = driver.clearCount
        controller.resetToDefault()
        XCTAssertNil(controller.currentKey)
        XCTAssertEqual(driver.clearCount, clearsBeforeReset + 1)

        // After reset, applying the same criteria again triggers a fresh apply.
        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: true, formatDescription: format))
        XCTAssertEqual(driver.applied.count, 2)
        controller.detach()
        XCTAssertEqual(driver.clearCount, clearsBeforeReset + 2)
    }

    func testMidStreamHdr10ToSdrRevertClearsCriteriaAndResolutionChangeReapplies() throws {
        let controller = TVDisplayModeController()
        let driver = SpyDisplayCriteriaDriver()
        controller.attach(driver: driver)
        let format1080 = try makeTestFormatDescription(width: 1920, height: 1080)
        let format4k = try makeTestFormatDescription(width: 3840, height: 2160)

        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: true, formatDescription: format4k))
        XCTAssertTrue(controller.isHdr10CriteriaActive)
        let clearsBeforeRevert = driver.clearCount

        // Mid-stream HDR10 -> SDR must clear PQ criteria before applying SDR criteria.
        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: false, formatDescription: format4k))
        XCTAssertFalse(controller.isHdr10CriteriaActive)
        XCTAssertEqual(driver.clearCount, clearsBeforeRevert + 1)
        XCTAssertEqual(driver.applied.count, 2)

        // Mid-stream resolution change (4K -> 1080p) at identical Hz/SDR must re-apply.
        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: false, formatDescription: format1080))
        XCTAssertEqual(driver.applied.count, 3)
    }

    #if os(tvOS)
    func testResetsCriteriaImmediatelyOnBackgroundNotification() throws {
        let center = NotificationCenter()
        let controller = TVDisplayModeController(center: center)
        let driver = SpyDisplayCriteriaDriver()
        controller.attach(driver: driver)
        let format = try makeTestFormatDescription()

        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: true, formatDescription: format))
        XCTAssertTrue(controller.isHdr10CriteriaActive)
        let clearsBefore = driver.clearCount

        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(controller.currentKey)
        XCTAssertFalse(controller.isHdr10CriteriaActive)
        XCTAssertGreaterThan(driver.clearCount, clearsBefore)
    }
    #endif
}
