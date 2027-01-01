// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation
import XCTest
@testable import DishEngine

/// The controllers store as the views read it.
@MainActor
final class ControllersStoreTests: XCTestCase {

    /// A second pad that is gone while the first failure still stands
    /// changes whose run the card shows and nothing else.
    func testASecondFailedApplyForAnotherPadIsPublishedThoughItsProgressIsTheSame() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        let first = container.poolSatellite("apply-first").id
        let second = container.poolSatellite("apply-second").id

        container.controllersStore.bind(slotId: "ghost-1", to: first)
        XCTAssertEqual(
            container.controllersStore.controllersFacts.apply,
            ApplyFact(slotId: "ghost-1", connectionId: first, progress: .failed(.padGone))
        )
        let applyInvalidated = AtomicBool(false)
        withObservationTracking {
            _ = container.controllersStore.controllersFacts.apply
        } onChange: {
            applyInvalidated.set(true)
        }

        container.controllersStore.bind(slotId: "ghost-2", to: second)

        XCTAssertEqual(
            container.controllersStore.controllersFacts.apply,
            ApplyFact(slotId: "ghost-2", connectionId: second, progress: .failed(.padGone))
        )
        XCTAssertTrue(applyInvalidated.get(), "the card must learn that the failure it shows is another pad's")
    }

    func testStoreForwardsInventoryPreferencesDeadzonesAndPadArrange() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        let store = container.controllersStore
        let pad = SatelliteModelFixture.pad.id
        let pc = container.poolSatellite("ctrl").id

        XCTAssertTrue(store.hasPhysicalControllerConnected)
        XCTAssertEqual(store.controllerNames(for: [pad]).count, 1)
        XCTAssertEqual(store.rememberedEmulations(slotId: pad), [:])
        XCTAssertEqual(store.unifiedBindingDraftSeed(slotId: pad, preselectedPcId: pc).destinationId, pc)
        XCTAssertEqual(store.bindingDraft(slotId: pad, picking: pc, keeping: .dualSense).emulateAs, .dualSense)

        store.setControllerName("Couch Pad", for: pad)
        store.setEmulatedType(slotId: pad, .switchPro)
        store.setTrackpadPick(slotId: pad, .mouse)
        store.setControllerFeature(slotId: pad, .rumble, enabled: false)
        store.setRumbleForwarded(false)
        store.setTouchpadForwarded(false)
        store.setMotionForwarded(false)
        store.setLightbarMode(.off)
        XCTAssertFalse(store.forwardingFacts.rumble)
        store.setSteamControllersOverBluetooth(true)
        XCTAssertNotEqual(store.steamBluetoothFacts, .off)
        store.setStickDeadzone(percent: 12, slotId: pad)
        store.setTriggerDeadzone(percent: 8, slotId: pad)
        store.resetDeadzones(slotId: pad)

        store.setPadSkin(.dualSense)
        store.updatePadCluster(
            skin: .dualSense,
            orientation: .landscape,
            cluster: .dpad,
            offsetX: 4,
            offsetY: -4,
            scale: 1.1,
            visible: true
        )
        XCTAssertEqual(store.onScreenPadPreferences.skin, .dualSense)
        store.resetPadArrange(skin: .dualSense, orientation: .landscape)

        store.applyBindingDraft(slotId: pad, connectionId: pc, emulateAs: .xboxWireless)
        store.dismissApply()
        store.undoAutoBoundControllers([pad])
        store.unbind(slotId: pad)
        store.forgetController(slotId: pad)
    }

    func testStoreForwardsSetupWizardIntents() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        let store = container.controllersStore
        let pc = container.poolSatellite("setup").id

        store.startSetup(.input)
        XCTAssertNotNil(store.setup)
        store.pickSetupInput(.onScreen)
        store.setupNext()
        store.answerLocalNetwork(allowed: true)
        store.pickSetupDestination(.satellite(id: pc))
        store.setSetupEmulateAs(.dualSense)
        store.setSetupMotion(true)
        store.setupBack()
        store.setupSkip()
        store.bindSetup()
        store.endSetup()
        XCTAssertNil(store.setup)
    }
}
