// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import os
import Security
import Synchronization

/// Storage for per-satellite pairing keys (64-char hex), keyed by the stable
/// satellite id (`mid:<machineId>` or `wifi:<ip>:<port>`). The pairing key
/// is the trust root of the protocol, so production keeps it in the
/// Keychain; tests inject the in-memory store. Safe from any thread.
package protocol KeyStore: Sendable {
    /// The stored key, or nil when absent or unreadable.
    func pairingKeyHex(for id: String) -> String?
    /// Insert or replace a key; false when the backing store refused it.
    @discardableResult
    func setPairingKeyHex(_ keyHex: String, for id: String) -> Bool
    /// Drop a key; returns false when the backing store kept it (an absent key is not kept).
    @discardableResult
    func removePairingKey(for id: String) -> Bool
    /// Ids of all live pairing keys currently held; nil when the backing store cannot list them.
    func pairingKeyIds() -> [String]?
    /// Pre-loads keys for the given satellite ids into any in-memory cache;
    /// called off `@MainActor` during startup so reconnects avoid Keychain IPC.
    func warmCache(ids: [String])
}

package extension KeyStore {
    func warmCache(ids _: [String]) {}
    func pairingKeyIds() -> [String]? {
        nil
    }
}

/// One generic-password item per satellite under Dish's service, readable
/// after the first unlock and never migrated to another device. Backed by an
/// in-memory `Mutex` cache warmed off `@MainActor` so startup, reconnect, and
/// re-key never stall the main thread on repeated `SecItemCopyMatching` IPC.
package final class KeychainKeyStore: KeyStore {
    static let service = "com.tinkernorth.dish.ios.pairing-key"
    /// Account prefix used for erased tombstones so `pairingKeyIds()` never
    /// mistakes an already-erased placeholder for a live Satellite pairing key.
    static let erasedAccountPrefix = "erased:"

    private static let log = Logger(subsystem: "com.tinkernorth.dish.ios", category: "keystore")

    /// Filters out empty accounts and `"erased:"` tombstones so `InstallIdentity`
    /// never loops trying to re-delete already-erased items.
    static func livePairingKeyIds(fromAccounts accounts: [String]) -> [String] {
        accounts.filter { !$0.isEmpty && !$0.hasPrefix(erasedAccountPrefix) }
    }

    private struct CacheState: Sendable {
        var generation: UInt64 = 0
        /// `id -> .some(hex)` for known keys, `id -> .some(nil)` for confirmed misses;
        /// transient Keychain errors are never cached so a post-unlock retry succeeds.
        var entries: [String: String?] = [:]
    }

    private let cache = Mutex(CacheState())

    package init() {}

    package func warmCache(ids: [String]) {
        for id in ids {
            _ = pairingKeyHex(for: id)
        }
    }

    package func pairingKeyHex(for id: String) -> String? {
        let (cached, startGen) = cache.withLock { state -> (String??, UInt64) in
            (state.entries[id], state.generation)
        }
        if let cached {
            return cached
        }
        var query = baseQuery(for: id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else {
            if status == errSecItemNotFound {
                return commitRead(nil, for: id, expectedGeneration: startGen)
            }
            Self.log.error("keychain read failed (\(status, privacy: .public))")
            return nil
        }
        guard let data = item as? Data, let hex = String(data: data, encoding: .utf8), !hex.isEmpty else {
            return commitRead(nil, for: id, expectedGeneration: startGen)
        }
        return commitRead(hex, for: id, expectedGeneration: startGen)
    }

    /// Commits a `SecItemCopyMatching` result only if no concurrent write or
    /// delete mutated the cache while Keychain IPC was in flight.
    private func commitRead(_ value: String?, for id: String, expectedGeneration: UInt64) -> String? {
        cache.withLock { state in
            if state.generation == expectedGeneration {
                state.entries[id] = .some(value)
                return value
            }
            if let fresh = state.entries[id] {
                return fresh
            }
            return value
        }
    }

    @discardableResult
    package func setPairingKeyHex(_ keyHex: String, for id: String) -> Bool {
        let payload = Data(keyHex.utf8)
        var add = baseQuery(for: id)
        add[kSecValueData as String] = payload
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(
                baseQuery(for: id) as CFDictionary,
                [
                    kSecValueData as String: payload,
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                ] as CFDictionary
            )
        }
        if status == errSecSuccess {
            cache.withLock { state in
                state.generation &+= 1
                state.entries[id] = .some(keyHex)
            }
        } else {
            Self.log.error("keychain write failed (\(status, privacy: .public))")
        }
        return status == errSecSuccess
    }

    @discardableResult
    package func removePairingKey(for id: String) -> Bool {
        let status = SecItemDelete(baseQuery(for: id) as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            cache.withLock { state in
                state.generation &+= 1
                state.entries[id] = .some(nil)
            }
            return true
        }
        Self.log.error("keychain delete failed (\(status, privacy: .public))")
        return false
    }

    /// Lists every live pairing key account stored under Dish's pairing-key service,
    /// filtering out empty accounts and `"erased:"` tombstones; nil if Keychain refused.
    package func pairingKeyIds() -> [String]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess, let items = found as? [[String: Any]] else {
            Self.log.error("keychain list failed (\(status, privacy: .public))")
            return nil
        }
        return Self.livePairingKeyIds(fromAccounts: items.compactMap { $0[kSecAttrAccount as String] as? String })
    }

    private func baseQuery(for id: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: id
        ]
    }
}

/// KeyStore wrapper used when `InstallIdentity.settle()` returns `.mixed`:
/// blocks reading or mixing copied Satellite pairing keys while still permitting
/// removals so the next launch can retry clearing them.
package final class MixedStandingKeyStore: KeyStore {
    private let backing: any KeyStore

    package init(wrapping backing: any KeyStore) {
        self.backing = backing
    }

    package func pairingKeyHex(for _: String) -> String? {
        nil
    }

    @discardableResult
    package func setPairingKeyHex(_: String, for _: String) -> Bool {
        false
    }

    @discardableResult
    package func removePairingKey(for id: String) -> Bool {
        backing.removePairingKey(for: id)
    }

    package func pairingKeyIds() -> [String]? {
        []
    }
}

/// The same contract over a dictionary, for tests and the loopback driver,
/// which run without a Keychain entitlement.
package final class InMemoryKeyStore: KeyStore {
    private let keys = Mutex<[String: String]>([:])

    package init() {}

    package func pairingKeyHex(for id: String) -> String? {
        keys.withLock { $0[id] }
    }

    @discardableResult
    package func setPairingKeyHex(_ keyHex: String, for id: String) -> Bool {
        keys.withLock { $0[id] = keyHex }
        return true
    }

    @discardableResult
    package func removePairingKey(for id: String) -> Bool {
        keys.withLock { $0[id] = nil }
        return true
    }

    package func pairingKeyIds() -> [String]? {
        keys.withLock { Array($0.keys).sorted() }
    }
}
