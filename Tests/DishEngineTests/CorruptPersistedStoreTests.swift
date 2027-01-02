// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Proves that EVERY JSON-backed and dictionary-backed persisted store in
/// `DishEngine` preserves corrupt blobs on disk / `UserDefaults` across
/// startup, reads, migrations, forgets, and unrelated saves (`X-15`).
@MainActor
final class CorruptPersistedStoreTests: XCTestCase {
    private static let corruptData = Data("{not valid json!!!".utf8)
    private static let corruptString = "{not valid json!!!"

    func testConnectionStorePreservesCorruptWifiListAndRefusals() throws {
        let defaults = try TestDefaults.fresh(self)
        defaults.set(Self.corruptData, forKey: "wifi_list")
        defaults.set(Self.corruptData, forKey: ConnectionStore.refusalsKey)

        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil))
        XCTAssertEqual(store.remembered(), [])
        store.remember(DiscoveredServer(name: "Den", ip: "10.0.0.5", machineId: "den-1"))
        store.forget("den-1")
        store.noteRefusal(of: "den-1")
        store.clearRefusal(of: "den-1")
        store.migrateRefusal(from: "a", to: "b", keepEvenIfKeyed: true)

        XCTAssertEqual(defaults.data(forKey: "wifi_list"), Self.corruptData, "corrupt wifi_list must never be overwritten")
        XCTAssertEqual(defaults.data(forKey: ConnectionStore.refusalsKey), Self.corruptData, "corrupt refusals must never be overwritten")
    }

    func testScreenGrantStoreAndBindingMemoryPreserveCorruptBlobs() throws {
        let defaults = try TestDefaults.fresh(self)
        defaults.set(Self.corruptData, forKey: ConnectionStore.screenGrantsKey)
        defaults.set(Self.corruptData, forKey: BindingMemoryStore.bindingsKey)

        let grants = ScreenGrantStore(defaults: defaults)
        XCTAssertEqual(grants.grants, [:])
        grants.recordGrant(true, for: "pc-1")
        grants.forget("pc-1")
        grants.migrate(from: "pc-1", to: "pc-2")
        XCTAssertEqual(defaults.data(forKey: ConnectionStore.screenGrantsKey), Self.corruptData)

        let bindings = BindingMemoryStore(defaults: defaults)
        XCTAssertEqual(bindings.bindings(), [])
        bindings.remember(RememberedSatelliteBinding(slotId: "pad", satelliteId: "pc-1"))
        bindings.migrateSatellite(from: "pc-1", to: "pc-2")
        bindings.forgetSatellite("pc-2")
        XCTAssertEqual(defaults.data(forKey: BindingMemoryStore.bindingsKey), Self.corruptData)
    }

    func testMoonlightHostStorePreservesCorruptHostsAndBindingsIndependently() throws {
        let defaults = try TestDefaults.fresh(self)
        defaults.set(Self.corruptData, forKey: MoonlightHostStore.hostsKey)

        let store = MoonlightHostStore(defaults: defaults)
        XCTAssertEqual(store.hosts(), [])
        store.put(RememberedMoonlightHost(host: MoonlightHost(name: "PC", address: "10.0.0.5"), paired: true))
        store.removeHost(id: "moonlight:10.0.0.5")
        MoonlightHostStore.clearDeviceBoundState(from: defaults)
        XCTAssertEqual(defaults.data(forKey: MoonlightHostStore.hostsKey), Self.corruptData)

        // Valid bindings remain writable when only hosts are corrupt.
        store.putBinding(RememberedMoonlightBinding(slotId: "pad", hostId: "moonlight:10.0.0.5", controllerType: 1))
        XCTAssertEqual(store.bindings().count, 1)

        // Now corrupt bindings independently.
        defaults.set(Self.corruptData, forKey: MoonlightHostStore.bindingsKey)
        XCTAssertEqual(store.bindings(), [])
        store.putBinding(RememberedMoonlightBinding(slotId: "pad2", hostId: "moonlight:10.0.0.5", controllerType: 1))
        store.removeBinding(slotId: "pad")
        XCTAssertEqual(defaults.data(forKey: MoonlightHostStore.bindingsKey), Self.corruptData)
    }

    func testCertPinsFileStoragePreservesCorruptFileOnSetAndForget() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dish-certpins-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cert-pins.json")
        try Self.corruptData.write(to: file)

        let pins = CertPins(file: file)
        XCTAssertNil(pins.pin(host: "10.0.0.5"))
        pins.setPin(host: "10.0.0.5", fingerprintHex: "aabbcc")
        pins.forget(host: "10.0.0.5")
        pins.flushForTests()

        XCTAssertEqual(try Data(contentsOf: file), Self.corruptData, "corrupt cert-pins.json must never be clobbered")
    }

    func testStreamSettingsStoresPreserveCorruptJsonAcrossSavesAndMigrations() throws {
        let defaults = try TestDefaults.fresh(self)
        defaults.set(Self.corruptData, forKey: GlobalStreamSettingsStore.storageKey)
        defaults.set(Self.corruptData, forKey: StreamQuickSettingsStore.storageKey)
        defaults.set(Self.corruptData, forKey: PerGameStreamSettingsStore.storageKey)

        let global = GlobalStreamSettingsStore(defaults: defaults)
        global.update { $0.frameRate = .fps120 }
        global.reset()
        XCTAssertEqual(defaults.data(forKey: GlobalStreamSettingsStore.storageKey), Self.corruptData)

        let perPc = StreamQuickSettingsStore(defaults: defaults)
        perPc.updateSparse(for: "pc-1") { $0.frameRate = .fps60 }
        perPc.migratePcId(from: "pc-1", to: "pc-2")
        perPc.reset(for: "pc-2")
        XCTAssertEqual(defaults.data(forKey: StreamQuickSettingsStore.storageKey), Self.corruptData)

        let perGame = PerGameStreamSettingsStore(defaults: defaults)
        perGame.updateSparse(for: "pc-1", appId: "hades") { $0.codec = .hevc }
        perGame.migratePcId(from: "pc-1", to: "pc-2")
        perGame.removeAll(forPcId: "pc-2")
        XCTAssertEqual(defaults.data(forKey: PerGameStreamSettingsStore.storageKey), Self.corruptData)
    }

    func testControllerStoresPreserveCorruptBlobs() throws {
        let defaults = try TestDefaults.fresh(self)
        defaults.set(Self.corruptString, forKey: SlotPreferenceStore.motionKey)
        defaults.set(Self.corruptString, forKey: TrackpadPickStore.picksKey)
        defaults.set(Self.corruptString, forKey: DeadzonePreferenceStore.keyPrefix + "pad-corrupt")
        defaults.set(Self.corruptData, forKey: "remembered_controllers_v1")

        let slots = SlotPreferenceStore(defaults: defaults)
        slots.set(.rumble, false, for: "pad-1")
        slots.set(.motion, false, for: "pad-1")
        XCTAssertEqual(defaults.string(forKey: SlotPreferenceStore.motionKey), Self.corruptString)
        XCTAssertNotNil(defaults.string(forKey: SlotPreferenceStore.rumbleKey), "healthy sibling feature key still persists")

        let trackpad = TrackpadPickStore(defaults: defaults)
        trackpad.setPick(.stick, for: "ble:1")
        XCTAssertEqual(defaults.string(forKey: TrackpadPickStore.picksKey), Self.corruptString)

        let deadzones = DeadzonePreferenceStore(defaults: defaults)
        deadzones.setZones(DeadzoneSetting(stickPercent: 15, triggerPercent: 10), for: "pad-healthy")
        deadzones.setZones(DeadzoneSetting(stickPercent: 15, triggerPercent: 10), for: "pad-corrupt")
        deadzones.reset("pad-corrupt")
        XCTAssertEqual(defaults.string(forKey: DeadzonePreferenceStore.keyPrefix + "pad-corrupt"), Self.corruptString)
        XCTAssertNotNil(defaults.string(forKey: DeadzonePreferenceStore.keyPrefix + "pad-healthy"))

        let remembered = RememberedControllerStore(defaults: defaults)
        remembered.remember(SatelliteModelFixture.pad)
        XCTAssertEqual(defaults.data(forKey: "remembered_controllers_v1"), Self.corruptData)
    }

    func testPadArrangeAndEmulationStoresPreserveCorruptBlobs() throws {
        let defaults = try TestDefaults.fresh(self)
        defaults.set(Self.corruptData, forKey: "pad_arrange_layouts_v1")
        defaults.set(Self.corruptData, forKey: "pad_control_mode_by_app_v1")
        defaults.set(Self.corruptString, forKey: "per_pc_emulated_pad")
        defaults.set(Self.corruptString, forKey: "controller_custom_names")
        defaults.set(Self.corruptString, forKey: ControllerTypeStore.typesKey)

        let arrange = PadArrangeStore(defaults: defaults)
        arrange.update(skin: .dualSense, orientation: .landscape, cluster: .dpad) { $0.scale = 1.1 }
        arrange.setRememberedControlMode(.hybrid, forAppKey: "pc-1::hades")
        arrange.migratePcId(from: "pc-1", to: "pc-2")
        arrange.forgetPc("pc-2")
        XCTAssertEqual(defaults.data(forKey: "pad_arrange_layouts_v1"), Self.corruptData)
        XCTAssertEqual(defaults.data(forKey: "pad_control_mode_by_app_v1"), Self.corruptData)

        let perPcEmu = PerPcEmulationStore(defaults: defaults)
        perPcEmu.remember(.xboxWireless, slotId: "pad", connectionId: "pc-1")
        perPcEmu.migrateConnection(from: "pc-1", to: "pc-2")
        perPcEmu.forgetConnection("pc-2")
        XCTAssertEqual(defaults.string(forKey: "per_pc_emulated_pad"), Self.corruptString)

        let names = ControllerNameStore(defaults: defaults)
        names.setName("Main Pad", for: "pad")
        XCTAssertEqual(defaults.string(forKey: "controller_custom_names"), Self.corruptString)

        let types = ControllerTypeStore(defaults: defaults)
        types.setType(.xboxWireless, for: "pad")
        XCTAssertEqual(defaults.string(forKey: ControllerTypeStore.typesKey), Self.corruptString)
    }
}
