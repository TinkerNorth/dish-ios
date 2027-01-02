// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// An install's device identity belongs to one device. Satellite's `deviceId`
// and Moonlight's `moonlight_uniqueid` are stored in the Keychain with
// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so they stay stable across
// app updates and reinstalls on the same device, while never travelling in
// iCloud, iTunes, or Quick Start backups to another device. Settling runs once
// at startup before any store reads ids, migrating pre-Keychain installs once
// and renewing cleanly if a backup was restored onto a different device.

import DishCore
import Foundation
import os
import Security
import Synchronization

/// Persistence seam for this device's non-migratable Satellite `deviceId` and
/// Moonlight `moonlight_uniqueid`. Production uses `ThisDeviceOnly` Keychain;
/// tests and UI harnesses inject `InMemoryInstallIdentityStore`.
package protocol InstallIdentityStore: Sendable {
    func readDeviceId() -> String?
    @discardableResult
    func writeDeviceId(_ value: String) -> Bool
    func readMoonlightUniqueId() -> String?
    @discardableResult
    func writeMoonlightUniqueId(_ value: String) -> Bool
}

/// Keychain-backed store keeping `deviceId` and `moonlight_uniqueid` strictly
/// on this device (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
package final class KeychainInstallIdentityStore: InstallIdentityStore {
    static let service = "com.tinkernorth.dish.ios.device-identity"
    static let satelliteAccount = "deviceId"
    static let moonlightAccount = "moonlight_uniqueid"

    private static let log = Logger(subsystem: "com.tinkernorth.dish.ios", category: "identity")

    package init() {}

    package func readDeviceId() -> String? {
        readValue(account: Self.satelliteAccount)
    }

    @discardableResult
    package func writeDeviceId(_ value: String) -> Bool {
        writeValue(value, account: Self.satelliteAccount)
    }

    package func readMoonlightUniqueId() -> String? {
        readValue(account: Self.moonlightAccount)
    }

    @discardableResult
    package func writeMoonlightUniqueId(_ value: String) -> Bool {
        writeValue(value, account: Self.moonlightAccount)
    }

    static func addAttributes(account: String, value: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account
        ]
    }

    private func readValue(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    @discardableResult
    private func writeValue(_ value: String, account: String) -> Bool {
        let add = Self.addAttributes(account: account, value: value)
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(
                baseQuery(account: account) as CFDictionary,
                [
                    kSecValueData as String: Data(value.utf8),
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                ] as CFDictionary
            )
        }
        if status != errSecSuccess {
            Self.log.error("identity keychain write failed (\(status, privacy: .public))")
        }
        return status == errSecSuccess
    }
}

/// Thread-safe in-memory identity store for unit tests, previews, and UI harnesses.
package final class InMemoryInstallIdentityStore: InstallIdentityStore {
    private struct State: Sendable {
        var deviceId: String?
        var moonlightUniqueId: String?
    }

    private let state: Mutex<State>

    package init(deviceId: String? = nil, moonlightUniqueId: String? = nil) {
        state = Mutex(State(deviceId: deviceId, moonlightUniqueId: moonlightUniqueId))
    }

    package func readDeviceId() -> String? {
        state.withLock(\.deviceId)
    }

    @discardableResult
    package func writeDeviceId(_ value: String) -> Bool {
        state.withLock { $0.deviceId = value }
        return true
    }

    package func readMoonlightUniqueId() -> String? {
        state.withLock(\.moonlightUniqueId)
    }

    @discardableResult
    package func writeMoonlightUniqueId(_ value: String) -> Bool {
        state.withLock { $0.moonlightUniqueId = value }
        return true
    }
}

/// Single owner settling this device's Satellite and Moonlight identifiers
/// before any store reads them.
package struct InstallIdentity {
    package enum Standing: Equatable, Sendable {
        /// Whatever the stores and Keychain hold belongs to this device.
        case own
        /// Renewal could not remove every prior Keychain secret; this run blocks
        /// reading/writing Satellite pairing keys and suppresses Moonlight identity minting.
        case mixed
    }

    package struct Settled: Equatable, Sendable {
        package let standing: Standing
        package let deviceId: String
        package let moonlightUniqueId: String
        /// Live Satellite pairing key ids confirmed at startup (nil when Keychain refused listing).
        package let confirmedPairingKeyIds: Set<String>?

        package init(
            standing: Standing,
            deviceId: String,
            moonlightUniqueId: String,
            confirmedPairingKeyIds: Set<String>? = nil
        ) {
            self.standing = standing
            self.deviceId = deviceId
            self.moonlightUniqueId = moonlightUniqueId
            self.confirmedPairingKeyIds = confirmedPairingKeyIds
        }
    }

    static let markKey = "install_identity_mark"
    private static let log = Logger(subsystem: "com.tinkernorth.dish.ios", category: "identity")

    /// Returns a `KeyStore` safe for `standing`: `.own` uses `backing` directly;
    /// `.mixed` blocks reading or writing copied Satellite pairing keys.
    static func effectiveKeyStore(standing: Standing, backing: any KeyStore) -> any KeyStore {
        standing == .own ? backing : MixedStandingKeyStore(wrapping: backing)
    }

    static func mintSatelliteDeviceId() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func mintMoonlightUniqueId() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(MoonlightHostStore.uniqueIdLength))
    }

    let defaults: UserDefaults
    let identityStore: any InstallIdentityStore
    let pairingKeyIds: () -> [String]?
    let removePairingKey: (String) -> Bool
    let hasMoonlightIdentity: () -> Bool
    let removeMoonlightIdentity: () -> Bool
    let mintDeviceId: () -> String
    let mintMoonlightId: () -> String

    init(
        defaults: UserDefaults,
        identityStore: any InstallIdentityStore,
        pairingKeyIds: @escaping () -> [String]?,
        removePairingKey: @escaping (String) -> Bool,
        hasMoonlightIdentity: @escaping () -> Bool,
        removeMoonlightIdentity: @escaping () -> Bool,
        mintDeviceId: @escaping () -> String = InstallIdentity.mintSatelliteDeviceId,
        mintMoonlightId: @escaping () -> String = InstallIdentity.mintMoonlightUniqueId
    ) {
        self.defaults = defaults
        self.identityStore = identityStore
        self.pairingKeyIds = pairingKeyIds
        self.removePairingKey = removePairingKey
        self.hasMoonlightIdentity = hasMoonlightIdentity
        self.removeMoonlightIdentity = removeMoonlightIdentity
        self.mintDeviceId = mintDeviceId
        self.mintMoonlightId = mintMoonlightId
    }

    /// Runs once at startup before any store reads `deviceId` or `moonlight_uniqueid`.
    func settle() -> Settled {
        let kcDeviceId = identityStore.readDeviceId()
        let kcMoonlightId = identityStore.readMoonlightUniqueId()
        let legacyDeviceId = defaults.string(forKey: ConnectionStore.legacyDeviceIdKey)
        let legacyMoonlightId = defaults.string(forKey: MoonlightHostStore.legacyUniqueIdKey)
        let listedPairingKeyIds = pairingKeyIds()
        let confirmedKeyIds = listedPairingKeyIds.map(Set.init)
        let hasRememberedTrust = !ConnectionStore.rememberedRows(from: defaults).isEmpty
            || MoonlightHostStore.hasPairedHost(in: defaults)
        let hasDeviceKeychainTrust = !(listedPairingKeyIds ?? []).isEmpty || hasMoonlightIdentity()

        let snapshot = InstallIdentitySnapshot(
            recordedMark: defaults.string(forKey: Self.markKey),
            keychainDeviceId: kcDeviceId,
            keychainMoonlightId: kcMoonlightId,
            legacyDefaultsDeviceId: legacyDeviceId,
            legacyDefaultsMoonlightId: legacyMoonlightId,
            hasRememberedTrust: hasRememberedTrust,
            hasDeviceKeychainTrust: hasDeviceKeychainTrust
        )
        switch resolveInstallIdentityVerdict(snapshot) {
        case .keep:
            return keepExisting(deviceId: kcDeviceId, moonlightId: kcMoonlightId, confirmedKeyIds: confirmedKeyIds)
        case .migrateFromLegacy:
            return migrate(
                kcDeviceId: kcDeviceId,
                kcMoonlightId: kcMoonlightId,
                legacyDeviceId: legacyDeviceId,
                legacyMoonlightId: legacyMoonlightId,
                confirmedKeyIds: confirmedKeyIds
            )
        case .mintFresh:
            return mintAndPersist(confirmedKeyIds: confirmedKeyIds)
        case .renew:
            return renewIdentity(listedPairingKeyIds: listedPairingKeyIds)
        }
    }

    private func keepExisting(deviceId: String?, moonlightId: String?, confirmedKeyIds: Set<String>?) -> Settled {
        let resolvedDevice = deviceId ?? mintDeviceId()
        let resolvedMoonlight = moonlightId ?? mintMoonlightId()
        defaults.set(installIdentityMark(deviceId: resolvedDevice), forKey: Self.markKey)
        defaults.removeObject(forKey: ConnectionStore.legacyDeviceIdKey)
        defaults.removeObject(forKey: MoonlightHostStore.legacyUniqueIdKey)
        return Settled(
            standing: .own,
            deviceId: resolvedDevice,
            moonlightUniqueId: resolvedMoonlight,
            confirmedPairingKeyIds: confirmedKeyIds
        )
    }

    private func migrate(
        kcDeviceId: String?,
        kcMoonlightId: String?,
        legacyDeviceId: String?,
        legacyMoonlightId: String?,
        confirmedKeyIds: Set<String>?
    ) -> Settled {
        let targetDevice = isValidSatelliteDeviceId(kcDeviceId)
            ? (kcDeviceId ?? mintDeviceId())
            : (isValidSatelliteDeviceId(legacyDeviceId) ? (legacyDeviceId ?? mintDeviceId()) : mintDeviceId())
        let targetMoonlight = isValidMoonlightUniqueId(kcMoonlightId)
            ? (kcMoonlightId ?? mintMoonlightId())
            : (isValidMoonlightUniqueId(legacyMoonlightId) ? (legacyMoonlightId ?? mintMoonlightId()) : mintMoonlightId())

        let devicePersisted = identityStore.writeDeviceId(targetDevice)
        let moonlightPersisted = identityStore.writeMoonlightUniqueId(targetMoonlight)
        if devicePersisted {
            defaults.removeObject(forKey: ConnectionStore.legacyDeviceIdKey)
        }
        if moonlightPersisted {
            defaults.removeObject(forKey: MoonlightHostStore.legacyUniqueIdKey)
        }
        if devicePersisted, moonlightPersisted {
            defaults.set(installIdentityMark(deviceId: targetDevice), forKey: Self.markKey)
        }
        return Settled(
            standing: .own,
            deviceId: targetDevice,
            moonlightUniqueId: targetMoonlight,
            confirmedPairingKeyIds: confirmedKeyIds
        )
    }

    private func mintAndPersist(confirmedKeyIds: Set<String>?) -> Settled {
        let freshDevice = mintDeviceId()
        let freshMoonlight = mintMoonlightId()
        let devicePersisted = identityStore.writeDeviceId(freshDevice)
        let moonlightPersisted = identityStore.writeMoonlightUniqueId(freshMoonlight)
        if devicePersisted, moonlightPersisted {
            defaults.set(installIdentityMark(deviceId: freshDevice), forKey: Self.markKey)
        }
        return Settled(
            standing: .own,
            deviceId: freshDevice,
            moonlightUniqueId: freshMoonlight,
            confirmedPairingKeyIds: confirmedKeyIds
        )
    }

    private func renewIdentity(listedPairingKeyIds: [String]?) -> Settled {
        guard let ids = listedPairingKeyIds else {
            Self.log.error("backup restore detected; Keychain unreadable, deferring renewal and blocking trust")
            return Settled(standing: .mixed, deviceId: mintDeviceId(), moonlightUniqueId: mintMoonlightId(), confirmedPairingKeyIds: [])
        }
        ConnectionStore.clearDeviceBoundState(from: defaults)
        MoonlightHostStore.clearDeviceBoundState(from: defaults)
        guard ids.allSatisfy(removePairingKey), removeMoonlightIdentity() else {
            Self.log.error("backup restore detected; Keychain kept prior secrets, blocking trust and retrying next launch")
            return Settled(standing: .mixed, deviceId: mintDeviceId(), moonlightUniqueId: mintMoonlightId(), confirmedPairingKeyIds: [])
        }
        let freshDevice = mintDeviceId()
        let freshMoonlight = mintMoonlightId()
        let devicePersisted = identityStore.writeDeviceId(freshDevice)
        let moonlightPersisted = identityStore.writeMoonlightUniqueId(freshMoonlight)
        if devicePersisted, moonlightPersisted {
            defaults.set(installIdentityMark(deviceId: freshDevice), forKey: Self.markKey)
        }
        Self.log.notice("backup restore detected; renewed device identity cleanly")
        return Settled(standing: .own, deviceId: freshDevice, moonlightUniqueId: freshMoonlight, confirmedPairingKeyIds: [])
    }
}
