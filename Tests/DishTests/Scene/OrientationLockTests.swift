// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import UIKit
import XCTest
@testable import Dish

/// The app delegate's answer, the mask for each orientation, and the device
/// the scene reads it for.
@MainActor
final class OrientationLockTests: XCTestCase {

    func testEachOrientationHasItsMask() {
        XCTAssertEqual(interfaceMask(.portrait), .portrait)
        XCTAssertEqual(interfaceMask(.landscape), .landscape)
        XCTAssertEqual(interfaceMask(.allButUpsideDown), .allButUpsideDown)
        XCTAssertEqual(interfaceMask(.any), .all)
    }

    func testAnIPadIsAPadAndEveryOtherIdiomAPhone() {
        XCTAssertEqual(deviceIdiom(.pad), .pad)
        for idiom in [UIUserInterfaceIdiom.phone, .unspecified, .tv, .carPlay, .mac, .vision] {
            XCTAssertEqual(deviceIdiom(idiom), .phone, "idiom \(idiom.rawValue)")
        }
    }

    func testInitialMaskMatchesDeviceIdiomAndFollowsUpdates() {
        XCTAssertEqual(initialInterfaceMask(for: .phone), .allButUpsideDown)
        XCTAssertEqual(initialInterfaceMask(for: .pad), .all)
        XCTAssertEqual(OrientationLock().mask, .allButUpsideDown)

        let phoneLock = OrientationLock(idiom: .phone)
        XCTAssertEqual(phoneLock.mask, .allButUpsideDown)
        phoneLock.follow(screenOrientation(for: .play(.gamepad), idiom: .phone))
        XCTAssertEqual(phoneLock.mask, .allButUpsideDown)
        phoneLock.follow(screenOrientation(for: nil, idiom: .phone))
        XCTAssertEqual(phoneLock.mask, .allButUpsideDown)

        let padLock = OrientationLock(idiom: .pad)
        XCTAssertEqual(padLock.mask, .all)
        padLock.follow(screenOrientation(for: .play(.gamepad), idiom: .pad))
        XCTAssertEqual(padLock.mask, .all)
    }
}
