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

    private func makeTestFormatDescription(
        width: Int32 = 1920,
        height: Int32 = 1080,
        isHdr10: Bool = false
    ) throws -> CMVideoFormatDescription {
        var extensions: CFDictionary?
        if isHdr10 {
            let dict: [CFString: Any] = [
                kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
                kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
                kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
                kCMFormatDescriptionExtension_BitsPerComponent: NSNumber(value: 10)
            ]
            extensions = dict as CFDictionary
        }
        var format: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_HEVC,
            width: width,
            height: height,
            extensions: extensions,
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

    func testHdr10ToSdrNeverAppliesStalePqFormatDescriptionAndReappliesOnRealSdrFormat() throws {
        let controller = TVDisplayModeController()
        let driver = SpyDisplayCriteriaDriver()
        controller.attach(driver: driver)
        let pq4k = try makeTestFormatDescription(width: 3840, height: 2160, isHdr10: true)
        let sdr4k = try makeTestFormatDescription(width: 3840, height: 2160, isHdr10: false)

        XCTAssertTrue(TVDisplayModeController.isFormatDescriptionHdr10(pq4k))
        XCTAssertFalse(TVDisplayModeController.isFormatDescriptionHdr10(sdr4k))

        // Start in 4K60 HDR10 with PQ format description.
        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: true, formatDescription: pq4k))
        XCTAssertEqual(driver.applied.count, 1)
        let clearsBefore = driver.clearCount

        // Stream switches to SDR while VideoToolbox still holds the stale PQ format description:
        // must clear HDMI criteria immediately and NEVER re-apply the PQ format description!
        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: false, formatDescription: pq4k))
        XCTAssertEqual(driver.clearCount, clearsBefore + 1)
        XCTAssertEqual(driver.applied.count, 1, "Stale HDR10 PQ format must NEVER be applied when isHdr10 == false")
        XCTAssertNil(controller.currentKey)
        XCTAssertFalse(controller.isHdr10CriteriaActive)

        // Repeated polls with stale PQ format do not spam clearCriteria.
        XCTAssertFalse(controller.apply(refreshHz: 60, isHdr10: false, formatDescription: pq4k))
        XCTAssertEqual(driver.clearCount, clearsBefore + 1)

        // Once the real SDR format description arrives, apply SDR cleanly!
        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: false, formatDescription: sdr4k))
        XCTAssertEqual(driver.applied.count, 2)
        XCTAssertEqual(controller.currentKey, TVDisplayModeKey(refreshHz: 60, isHdr10: false))

        // Re-entering HDR10: initial SDR format then real PQ format at same (60, true) must re-apply!
        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: true, formatDescription: sdr4k))
        XCTAssertEqual(driver.applied.count, 3)
        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: true, formatDescription: pq4k))
        XCTAssertEqual(driver.applied.count, 4, "Dynamic range change on formatDescription must re-apply even at same key")
    }

    #if os(tvOS)
    func testIgnoresWillResignActiveAndResetsOnBackgroundNotification() throws {
        let center = NotificationCenter()
        let controller = TVDisplayModeController(center: center)
        let driver = SpyDisplayCriteriaDriver()
        controller.attach(driver: driver)
        let format = try makeTestFormatDescription()

        XCTAssertTrue(controller.apply(refreshHz: 60, isHdr10: true, formatDescription: format))
        XCTAssertTrue(controller.isHdr10CriteriaActive)
        let clearsBefore = driver.clearCount

        // Control Center / Siri (willResignActive) must NOT cause HDMI double-blackout.
        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(controller.currentKey, TVDisplayModeKey(refreshHz: 60, isHdr10: true))
        XCTAssertTrue(controller.isHdr10CriteriaActive)
        XCTAssertEqual(driver.clearCount, clearsBefore)

        // True backgrounding (didEnterBackground) resets HDMI output cleanly.
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(controller.currentKey)
        XCTAssertFalse(controller.isHdr10CriteriaActive)
        XCTAssertGreaterThan(driver.clearCount, clearsBefore)
    }
    #endif
}
