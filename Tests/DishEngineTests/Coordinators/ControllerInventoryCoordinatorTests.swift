// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// The bridge's slots become the shell's facts, and the controller page's
/// intents reach the stores and the pads' feeds.
@MainActor
final class ControllerInventoryCoordinatorTests: XCTestCase {

    private let dualSense = ControllerSlot(
        id: "gc:Sony:DualSense",
        name: "DualSense Wireless Controller",
        link: .usbC,
        capabilities: ControllerCapabilities(
            hasMotion: true,
            hasTouchpad: true,
            hasRumble: true,
            hasLightbar: true,
            hasBattery: true,
            hasTriggerEffects: true,
            hasPlayerLeds: true
        ),
        battery: BatteryReading(level: 84, state: .charging),
        family: .dualSense
    )

    private let xbox = ControllerSlot(
        id: "gc:Microsoft:Xbox",
        name: "Xbox Wireless Controller",
        capabilities: ControllerCapabilities(hasRumble: true, hasBattery: true),
        family: .xbox
    )

    private let remote = ControllerSlot(id: "gc:Apple:Remote", name: "Siri Remote", readable: false)

    private func makeContainer(_ slots: [ControllerSlot]) throws -> (AppContainer, FakeControllerSource) {
        let source = FakeControllerSource(slots: slots)
        return try (makeIsolatedContainer(defaults: TestDefaults.fresh(self), controllerSource: source), source)
    }

    /// The scene reads the hardware's port and hands it in; a container told
    /// nothing takes the port that needs no note.
    func testThePortTheSceneReadsRidesTheFacts() throws {
        let (container, _) = try makeContainer([])
        XCTAssertEqual(container.shellFacts.port, .usbC)
        var seams = AppContainerSeams()
        seams.devicePort = .lightning
        let lightning = try makeIsolatedContainer(defaults: TestDefaults.fresh(self), seams: seams)
        XCTAssertEqual(lightning.shellFacts.port, .lightning)
    }

    /// With no pad, the on-screen controller is still listed, as Android's
    /// Virtual Controller always is; setup has no pad to offer.
    func testNoPadLeavesTheOnScreenControllerAloneAndNoAttachedPad() throws {
        let (container, _) = try makeContainer([])
        XCTAssertEqual(container.shellFacts.controllers.map(\.id), [onScreenSlotId])
        XCTAssertEqual(container.shellFacts.attachedPads, [])
    }

    func testEveryListedPadIsAControllerWithTheSwitchesItsHardwareCarries() throws {
        let (container, _) = try makeContainer([dualSense, xbox, remote])
        let controllers = container.shellFacts.controllers
        XCTAssertEqual(controllers.map(\.id), [dualSense.id, xbox.id, remote.id, onScreenSlotId], "the pads, then the on-screen controller")
        let first = try XCTUnwrap(controllers.first)
        XCTAssertEqual(first.name, "DualSense Wireless Controller")
        XCTAssertEqual(first.link, .usbC)
        XCTAssertEqual(first.batteryPercent, 84)
        XCTAssertNil(first.destination, "nothing is bound until the network wave binds it")
        XCTAssertEqual(first.family, .dualSense)
        XCTAssertEqual(first.emulateAs, .dualSense, "the family's own type")
        XCTAssertEqual(first.features.map(\.feature), SlotSwitch.allCases)
        XCTAssertTrue(first.features.allSatisfy(\.enabled))
        XCTAssertEqual(controllers[1].features.map(\.feature), [.rumble])
        XCTAssertEqual(controllers[1].emulateAs, .xboxWireless)
        XCTAssertFalse(controllers[2].supported, "a pad without the extended profile is listed, not read")
    }

    func testSetupIsOfferedTheReadablePadsWithTheirFamilies() throws {
        let (container, _) = try makeContainer([dualSense, remote])
        XCTAssertEqual(container.shellFacts.attachedPads, [
            AttachedPadFact(id: dualSense.id, name: dualSense.name, family: .dualSense, link: .usbC, batteryPercent: 84)
        ])
    }

    func testTheFactsFollowTheSourcesSlots() throws {
        let (container, source) = try makeContainer([])
        source.slots = [xbox]
        XCTAssertEqual(container.shellFacts.controllers.map(\.id), [xbox.id, onScreenSlotId])
    }

    func testAFlippedSwitchIsTheControllersFactAndItsFlags() throws {
        let (container, _) = try makeContainer([dualSense])
        container.controllersStore.setControllerFeature(slotId: dualSense.id, .rumble, enabled: false)
        let rumble = container.shellFacts.controllers.first?.features.first { $0.feature == .rumble }
        XCTAssertEqual(rumble?.enabled, false)
        XCTAssertFalse(container.forwardingFlags(slotId: dualSense.id).rumble)
        XCTAssertTrue(container.forwardingFlags(slotId: dualSense.id).motion)
    }

    func testAnEmulatedTypeIsPickedAndTheFamilysOwnClearsThePick() throws {
        let (container, _) = try makeContainer([dualSense])
        container.controllersStore.setEmulatedType(slotId: dualSense.id, .xboxWireless)
        XCTAssertEqual(container.shellFacts.controllers.first?.emulateAs, .xboxWireless)
        XCTAssertEqual(container.pads.types.typeFor(dualSense.id), .xboxWireless)
        container.controllersStore.setEmulatedType(slotId: dualSense.id, .dualSense)
        XCTAssertEqual(container.shellFacts.controllers.first?.emulateAs, .dualSense)
        XCTAssertNil(container.pads.types.typeFor(dualSense.id), "the family's own type is no pick")
    }

    func testTheDeadZonesReachThePadsFeedAsTheyChange() throws {
        let (container, source) = try makeContainer([dualSense])
        let recorder = InputRecorder()
        source.processor.route(recorder.route)
        let feed = source.processor.feed(for: dualSense.id)
        container.controllersStore.setStickDeadzone(percent: 30, slotId: dualSense.id)
        feed.publish(GamepadReport(lx: 9000))
        container.controllersStore.resetDeadzones(slotId: dualSense.id)
        feed.publish(GamepadReport(lx: 9000))
        container.controllersStore.setTriggerDeadzone(percent: 30, slotId: dualSense.id)
        feed.publish(GamepadReport(lt: 60))
        XCTAssertEqual(recorder.reports.map(\.report), [GamepadReport(), GamepadReport(lx: 9000), GamepadReport()])
        XCTAssertEqual(container.pads.deadzones.zones(for: dualSense.id).triggerPercent, 30)
    }

    func testStoredDeadZonesReachThePadFromItsFirstReport() throws {
        let defaults = try TestDefaults.fresh(self)
        DeadzonePreferenceStore(defaults: defaults).setZones(DeadzoneSetting(stickFlat: 20000, triggerFlat: 0), for: "pad")
        let source = FakeControllerSource()
        _ = makeIsolatedContainer(defaults: defaults, controllerSource: source)
        let recorder = InputRecorder()
        source.processor.route(recorder.route)
        source.processor.feed(for: "pad").publish(GamepadReport(lx: 15000))
        XCTAssertEqual(recorder.reports.map(\.report.lx), [0])
    }

    func testEachTunedPadsDeadZonesAreFactsAndAResetForgetsThem() throws {
        let (container, _) = try makeContainer([dualSense])
        XCTAssertEqual(container.shellFacts.deadzones, [:], "a pad never tuned has no entry, so it reads the defaults")
        container.controllersStore.setStickDeadzone(percent: 20, slotId: dualSense.id)
        container.controllersStore.setTriggerDeadzone(percent: 12, slotId: dualSense.id)
        XCTAssertEqual(container.shellFacts.deadzones[dualSense.id]?.stickPercent, 20)
        XCTAssertEqual(container.shellFacts.deadzones[dualSense.id]?.triggerPercent, 12)
        container.controllersStore.resetDeadzones(slotId: dualSense.id)
        XCTAssertEqual(container.shellFacts.deadzones, [:])
    }

    func testTheGlobalSwitchesAreFactsAndOverrideEveryPadsOwn() throws {
        let (container, _) = try makeContainer([dualSense])
        XCTAssertEqual(container.shellFacts.forwarding, ForwardingFlags(), "a fresh install has everything on")
        container.controllersStore.setRumbleForwarded(false)
        container.controllersStore.setTouchpadForwarded(false)
        container.controllersStore.setMotionForwarded(false)
        container.controllersStore.setLightbarMode(.off)
        XCTAssertEqual(
            container.shellFacts.forwarding,
            ForwardingFlags(motion: false, touchpad: false, rumble: false, lightbar: false, triggerEffects: true, playerLeds: true)
        )
        let flags = container.forwardingFlags(slotId: dualSense.id)
        XCTAssertFalse(flags.rumble)
        XCTAssertFalse(flags.touchpad)
        XCTAssertFalse(flags.motion)
        XCTAssertFalse(flags.lightbar)
        XCTAssertTrue(flags.triggerEffects, "the pad's own switch still decides what has no global one")
        container.controllersStore.setRumbleForwarded(true)
        XCTAssertTrue(container.forwardingFlags(slotId: dualSense.id).rumble)
    }

    func testTheGlobalSwitchesAreKeptUnderTheDesktopsKeys() throws {
        let defaults = try TestDefaults.fresh(self)
        let container = makeIsolatedContainer(defaults: defaults)
        container.controllersStore.setRumbleForwarded(false)
        container.controllersStore.setLightbarMode(.off)
        XCTAssertEqual(defaults.object(forKey: "feature_rumble_enabled") as? Bool, false)
        XCTAssertEqual(defaults.string(forKey: "feature_lightbar_mode"), "off")
    }

    /// The scene fills the seam with the device's own battery; the bridge
    /// the container builds is the one that weighs it against each pad's.
    func testTheModelHandsTheDevicesBatteryToTheBridgeItBuilds() throws {
        let battery = FakeDeviceBattery(BatteryReading(level: 30, state: .discharging))
        var seams = AppContainerSeams()
        seams.deviceBattery = battery
        let container = try makeIsolatedContainer(defaults: TestDefaults.fresh(self), controllerSource: nil, seams: seams)
        let bridge = try XCTUnwrap(container.pads.source as? GameControllerInput)
        XCTAssertTrue(bridge.deviceBattery === battery)
    }

    func testDirectInventoryCoordinatorQueriesDeadzonesTrackpadsAndHelpers() throws {
        let (container, _) = try makeContainer([dualSense])
        let inventory = container.coordinators.inventory

        XCTAssertTrue(inventory.hasPhysicalControllerConnected)
        XCTAssertEqual(inventory.forwardingFacts, ForwardingFlags())
        XCTAssertEqual(inventory.steamBluetoothFacts, .off)
        XCTAssertEqual(inventory.attachedPadFacts.map(\.id), [dualSense.id])
        XCTAssertTrue(inventory.controllerFacts.contains { $0.id == dualSense.id })
        XCTAssertEqual(inventory.controllerNames(for: [dualSense.id]), [dualSense.name])

        inventory.rememberPhysicalControllerIfPresent(dualSense.id)
        XCTAssertNil(inventory.trackpadPick(slotId: dualSense.id))
        inventory.pushTrackpadPicks()
        inventory.resumeSteamControllers()
        inventory.applyStoredDeadzones()

        XCTAssertFalse(inventory.motionFact(slotId: dualSense.id).carries)
        XCTAssertNil(inventory.controllerRecordFact(.gameController(category: "DualSense")))
        XCTAssertEqual(controllerLink(.usbC), .usbC)
        XCTAssertEqual(controllerLink(.bluetooth), .bluetooth)
    }
}
