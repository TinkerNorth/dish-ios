// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import UIKit
import XCTest
@testable import Dish

/// The app delegate's answer, the mask for each orientation, the device
/// the scene reads it for, and Home Screen Quick Action delivery.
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

    func testQuickActionParsingRoutingAndDynamicCap() {
        XCTAssertEqual(quickAction(type: QuickActionType.openGamepad, pcId: nil), .openGamepad)
        XCTAssertEqual(quickAction(type: QuickActionType.openMouse, pcId: nil), .openMouse)
        XCTAssertEqual(quickAction(type: QuickActionType.addController, pcId: nil), .addController)
        XCTAssertEqual(quickAction(type: QuickActionType.connectPC, pcId: "lr"), .connectToPC(id: "lr"))
        XCTAssertNil(quickAction(type: QuickActionType.connectPC, pcId: ""))
        XCTAssertNil(quickAction(type: "com.example.unknown", pcId: nil))

        XCTAssertEqual(quickActionEvents(for: .openGamepad), [.wake, .openPlay(.gamepad)])
        XCTAssertEqual(quickActionEvents(for: .openMouse), [.wake, .openPlay(.mouse)])
        XCTAssertEqual(quickActionEvents(for: .addController), [.wake, .openSetup(.addController)])
        XCTAssertEqual(quickActionEvents(for: .connectToPC(id: "lr")), [.connectTo(id: "lr")])

        let offline = ConnectionFact(id: "a", name: "Alpha PC", address: "192.168.1.10", kind: .satellite, state: .offline(lastSeen: nil))
        let online = ConnectionFact(
            id: "b",
            name: "Living Room PC",
            address: "192.168.1.24",
            kind: .satellite,
            state: .online(latencyMs: 3, controllers: 1)
        )
        let revoked = ConnectionFact(id: "c", name: "Revoked PC", address: "192.168.1.30", kind: .satellite, state: .needsPairing)
        let dynamic = dynamicQuickActions(paired: [revoked, offline, online])
        XCTAssertEqual(dynamic.count, 1, "at most 1 dynamic item alongside 3 static items keeps total <= 4")
        XCTAssertEqual(dynamic.first?.pcId, "b", "online PC takes top priority")
        XCTAssertEqual(dynamic.first?.title, "Connect to Living Room PC")
        XCTAssertEqual(dynamicQuickActions(paired: [revoked]), [])
    }

    func testOrientationLockBuffersColdShortcutAndDishSceneDelegateForwardsViaInjectedClosure() {
        let lock = OrientationLock()
        let coldItem = UIApplicationShortcutItem(type: QuickActionType.openGamepad, localizedTitle: "Open gamepad")
        XCTAssertTrue(lock.receiveShortcutItem(coldItem))

        var received: [QuickAction] = []
        lock.bindQuickActionHandler { received.append($0) }
        XCTAssertEqual(received, [.openGamepad], "cold-launch shortcut drains when scene binds")

        let warmItem = UIApplicationShortcutItem(
            type: QuickActionType.connectPC,
            localizedTitle: "Connect to Living Room PC",
            localizedSubtitle: nil,
            icon: nil,
            userInfo: [QuickActionType.pcIdKey: "lr" as NSString]
        )
        let delegate = DishSceneDelegate { action in
            received.append(action)
            return true
        }
        XCTAssertTrue(delegate.handleShortcutItem(warmItem))
        XCTAssertEqual(received, [.openGamepad, .connectToPC(id: "lr")])
        XCTAssertFalse(delegate.handleShortcutItem(UIApplicationShortcutItem(type: "unknown", localizedTitle: "Nope")))
    }
}
