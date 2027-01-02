// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Security
import XCTest
@testable import DishEngine

/// End-to-end startup settling for `InstallIdentity`: `ThisDeviceOnly` Keychain
/// storage, one-time legacy migration, backup-restore renewal, and `.mixed`
/// standing safety when Keychain refuses cleanup.
@MainActor
final class InstallIdentityTests: XCTestCase {

    private final class RefusingIdentityStore: InstallIdentityStore {
        func readDeviceId() -> String? {
            nil
        }

        func writeDeviceId(_: String) -> Bool {
            false
        }

        func readMoonlightUniqueId() -> String? {
            nil
        }

        func writeMoonlightUniqueId(_: String) -> Bool {
            false
        }
    }

    func testFreshInstallMintsIntoIdentityStoreAndNeverWritesIdsToUserDefaults() throws {
        let defaults = try TestDefaults.fresh(self)
        let store = InMemoryInstallIdentityStore()
        let settled = InstallIdentity(
            defaults: defaults,
            identityStore: store,
            pairingKeyIds: { [] },
            removePairingKey: { _ in true },
            hasMoonlightIdentity: { false },
            removeMoonlightIdentity: { true }
        ).settle()

        XCTAssertEqual(settled.standing, .own)
        XCTAssertEqual(store.readDeviceId(), settled.deviceId)
        XCTAssertEqual(store.readMoonlightUniqueId(), settled.moonlightUniqueId)
        XCTAssertEqual(settled.moonlightUniqueId.count, MoonlightHostStore.uniqueIdLength)
        XCTAssertNil(defaults.string(forKey: ConnectionStore.legacyDeviceIdKey))
        XCTAssertNil(defaults.string(forKey: MoonlightHostStore.legacyUniqueIdKey))
        XCTAssertEqual(
            defaults.string(forKey: InstallIdentity.markKey),
            installIdentityMark(deviceId: settled.deviceId)
        )
    }

    func testInPlaceUpdateMigratesLegacyIdsOnceAndPreservesOnWriteRefusal() throws {
        let defaults = try TestDefaults.fresh(self)
        let legacyDev = "1234567890abcdef1234567890abcdef"
        let legacyMl = "fedcba0987654321"
        defaults.set(legacyDev, forKey: ConnectionStore.legacyDeviceIdKey)
        defaults.set(legacyMl, forKey: MoonlightHostStore.legacyUniqueIdKey)

        // When Keychain write fails, legacy defaults must NOT be deleted.
        _ = InstallIdentity(
            defaults: defaults,
            identityStore: RefusingIdentityStore(),
            pairingKeyIds: { ["mid:pc"] },
            removePairingKey: { _ in true },
            hasMoonlightIdentity: { true },
            removeMoonlightIdentity: { true }
        ).settle()
        XCTAssertEqual(defaults.string(forKey: ConnectionStore.legacyDeviceIdKey), legacyDev)
        XCTAssertEqual(defaults.string(forKey: MoonlightHostStore.legacyUniqueIdKey), legacyMl)

        // Once Keychain accepts writes, legacy defaults are migrated and removed.
        let store = InMemoryInstallIdentityStore()
        let settled = InstallIdentity(
            defaults: defaults,
            identityStore: store,
            pairingKeyIds: { ["mid:pc"] },
            removePairingKey: { _ in true },
            hasMoonlightIdentity: { true },
            removeMoonlightIdentity: { true }
        ).settle()

        XCTAssertEqual(settled.standing, .own)
        XCTAssertEqual(settled.deviceId, legacyDev)
        XCTAssertEqual(settled.moonlightUniqueId, legacyMl)
        XCTAssertEqual(store.readDeviceId(), legacyDev)
        XCTAssertEqual(store.readMoonlightUniqueId(), legacyMl)
        XCTAssertNil(defaults.string(forKey: ConnectionStore.legacyDeviceIdKey))
        XCTAssertNil(defaults.string(forKey: MoonlightHostStore.legacyUniqueIdKey))
    }

    func testRestoredBackupRenewsIdsClearsDeviceBoundTrustAndKeepsPcListAndPins() throws {
        let defaults = try TestDefaults.fresh(self)
        let oldDev = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let oldMl = "1111222233334444"
        let pins = CertPins(file: nil)
        pins.setPin(host: "192.168.1.50", fingerprintHex: "deadbeef")

        // Seed pre-update backup state: remembered PC + paired Moonlight + screen grant + refusal,
        // restored onto a new device whose Keychain has zero pairing keys and zero Moonlight key.
        defaults.set(oldDev, forKey: ConnectionStore.legacyDeviceIdKey)
        defaults.set(oldMl, forKey: MoonlightHostStore.legacyUniqueIdKey)
        let connStore = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: pins)
        connStore.remember(DiscoveredServer(name: "Desk", ip: "192.168.1.50", machineId: "desk-1"))
        let grants = ScreenGrantStore(defaults: defaults)
        grants.recordGrant(true, for: "mid:desk-1")
        let hostStore = MoonlightHostStore(defaults: defaults)
        hostStore.put(RememberedMoonlightHost(host: MoonlightHost(name: "Sun", address: "192.168.1.50"), paired: true))

        let identityStore = InMemoryInstallIdentityStore()
        let settled = InstallIdentity(
            defaults: defaults,
            identityStore: identityStore,
            pairingKeyIds: { [] },
            removePairingKey: { _ in true },
            hasMoonlightIdentity: { false },
            removeMoonlightIdentity: { true }
        ).settle()

        XCTAssertEqual(settled.standing, .own)
        XCTAssertNotEqual(settled.deviceId, oldDev, "restored device must mint a fresh Satellite deviceId")
        XCTAssertNotEqual(settled.moonlightUniqueId, oldMl, "restored device must mint a fresh Moonlight uniqueId")
        XCTAssertEqual(ConnectionStore.rememberedRows(from: defaults).map(\.id), ["mid:desk-1"], "PC list stays")
        XCTAssertEqual(pins.pin(host: "192.168.1.50"), "deadbeef", "TOFU pins stay")
        XCTAssertNil(defaults.data(forKey: ConnectionStore.screenGrantsKey), "device-bound grants go")
        XCTAssertEqual(MoonlightHostStore(defaults: defaults).host(id: "moonlight:192.168.1.50")?.paired, false)
    }

    func testRenewalWithRefusedKeychainCleanupReturnsMixedStandingAndBlocksKeys() throws {
        let defaults = try TestDefaults.fresh(self)
        let oldMark = installIdentityMark(deviceId: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        defaults.set(oldMark, forKey: InstallIdentity.markKey)

        let keyStore = InMemoryKeyStore()
        keyStore.setPairingKeyHex(String(repeating: "aa", count: 32), for: "mid:desk")
        let identityStore = InMemoryInstallIdentityStore(
            deviceId: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            moonlightUniqueId: "5555666677778888"
        )

        var removedIds: [String] = []
        let settled = InstallIdentity(
            defaults: defaults,
            identityStore: identityStore,
            pairingKeyIds: { keyStore.pairingKeyIds() },
            removePairingKey: { id in
                removedIds.append(id)
                return false
            },
            hasMoonlightIdentity: { true },
            removeMoonlightIdentity: { true }
        ).settle()

        XCTAssertEqual(settled.standing, .mixed)
        XCTAssertEqual(removedIds, ["mid:desk"])
        XCTAssertEqual(defaults.string(forKey: InstallIdentity.markKey), oldMark, "mark stays mismatched so next launch retries")

        let guarded = InstallIdentity.effectiveKeyStore(standing: settled.standing, backing: keyStore)
        XCTAssertNil(guarded.pairingKeyHex(for: "mid:desk"), ".mixed must never present copied keys")
        XCTAssertFalse(guarded.setPairingKeyHex("ff", for: "mid:desk"))

        // Unreadable Keychain (pairingKeyIds() == nil) during renewal must defer without clearing UserDefaults.
        defaults.set(["mid:desk"], forKey: ConnectionStore.refusalsKey)
        let deferred = InstallIdentity(
            defaults: defaults,
            identityStore: identityStore,
            pairingKeyIds: { nil },
            removePairingKey: { _ in true },
            hasMoonlightIdentity: { false },
            removeMoonlightIdentity: { true }
        ).settle()
        XCTAssertEqual(deferred.standing, .mixed)
        XCTAssertEqual(
            defaults.stringArray(forKey: ConnectionStore.refusalsKey),
            ["mid:desk"],
            "transient Keychain unreadability must not prematurely clear UserDefaults"
        )
    }

    func testSameDeviceReinstallKeepsKeychainIdentity() throws {
        let defaults = try TestDefaults.fresh(self)
        let existingDevice = "cccccccccccccccccccccccccccccccc"
        let existingMoonlight = "9999aaaabbbbcccc"
        let identityStore = InMemoryInstallIdentityStore(deviceId: existingDevice, moonlightUniqueId: existingMoonlight)

        let settled = InstallIdentity(
            defaults: defaults,
            identityStore: identityStore,
            pairingKeyIds: { [] },
            removePairingKey: { _ in true },
            hasMoonlightIdentity: { true },
            removeMoonlightIdentity: { true }
        ).settle()

        XCTAssertEqual(settled.standing, .own)
        XCTAssertEqual(settled.deviceId, existingDevice)
        XCTAssertEqual(settled.moonlightUniqueId, existingMoonlight)
        XCTAssertEqual(defaults.string(forKey: InstallIdentity.markKey), installIdentityMark(deviceId: existingDevice))
    }

    func testKeychainInstallIdentityStoreUsesAfterFirstUnlockThisDeviceOnly() {
        let attrs = KeychainInstallIdentityStore.addAttributes(account: "deviceId", value: "abc")
        XCTAssertEqual(
            attrs[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        XCTAssertEqual(attrs[kSecAttrService as String] as? String, KeychainInstallIdentityStore.service)
    }
}
