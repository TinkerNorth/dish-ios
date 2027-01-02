// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Security

/// Durable storage seam for TOFU TLS certificate pins (`FileCertPinStorage` on
/// iOS, `KeychainCertPinStorage` on tvOS where Application Support is purgeable).
package protocol CertPinStorage: Sendable {
    func load() -> [String: String]
    func loadResult() -> PersistedJsonLoad<[String: String]>
    func save(_ pins: [String: String])
}

package extension CertPinStorage {
    func loadResult() -> PersistedJsonLoad<[String: String]> {
        .loaded(load())
    }
}

/// File-backed TOFU pin storage under Application Support (iOS/iPadOS).
package struct FileCertPinStorage: CertPinStorage {
    package let file: URL

    package init(file: URL) {
        self.file = file
    }

    package func load() -> [String: String] {
        switch loadResult() {
        case let .loaded(pins): pins
        case .missing, .corrupt: [:]
        }
    }

    package func loadResult() -> PersistedJsonLoad<[String: String]> {
        PersistedJsonStore.loadFile([String: String].self, from: file)
    }

    package func save(_ pins: [String: String]) {
        guard let data = try? JSONEncoder().encode(pins) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// Keychain-backed TOFU pin storage required on tvOS (where `Application Support`
/// and `Documents` are non-durable and may be purged by the OS).
package struct KeychainCertPinStorage: CertPinStorage {
    package let service: String
    package let account: String

    package init(service: String = "com.tinkernorth.dish.cert-pins", account: String = "tofu-pins") {
        self.service = service
        self.account = account
    }

    package func load() -> [String: String] {
        switch loadResult() {
        case let .loaded(pins): pins
        case .missing, .corrupt: [:]
        }
    }

    package func loadResult() -> PersistedJsonLoad<[String: String]> {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return .missing
        }
        guard status == errSecSuccess, let data = result as? Data,
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else
        {
            return .corrupt
        }
        return .loaded(decoded)
    }

    package func save(_ pins: [String: String]) {
        let baseQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        if pins.isEmpty {
            _ = SecItemDelete(baseQuery as CFDictionary)
            return
        }
        guard let data = try? JSONEncoder().encode(pins) else { return }
        let update: [CFString: Any] = [kSecValueData: data]
        let status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData] = data
            addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            _ = SecItemAdd(addQuery as CFDictionary, nil)
        }
    }
}

/// The TOFU pins: each satellite host's SHA-256 certificate fingerprint,
/// pinned on first contact. The TLS delegate reads and writes them on
/// URLSession's queue while the main actor may be migrating one, so in-memory
/// state sits behind a `TrackedLock` and persistence runs asynchronously
/// on a dedicated serial `.utility` queue — never holding the lock across
/// storage I/O and never blocking `@MainActor`. Nil storage keeps them in memory.
package final class CertPins: Sendable {
    private struct State: Sendable {
        var loaded: Bool
        var corrupt = false
        var values: [String: String]
        var removed: Set<String>
    }

    private let pins: TrackedLock<State>
    private let storage: (any CertPinStorage)?
    private let ioQueue = DispatchQueue(label: "com.tinkernorth.dish.certpins.io", qos: .utility)

    package init(storage: (any CertPinStorage)?) {
        self.storage = storage
        pins = TrackedLock(State(loaded: storage == nil, values: [:], removed: []), "connection.pins")
        if storage != nil {
            ioQueue.async {
                self.ensureLoaded()
            }
        }
    }

    package convenience init(file: URL?) {
        self.init(storage: file.map(FileCertPinStorage.init))
    }

    /// `Application Support/Dish/cert-pins.json` in the app's container (iOS).
    package static func defaultFile() -> URL? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return base?.appendingPathComponent("Dish", isDirectory: true).appendingPathComponent("cert-pins.json")
    }

    /// Platform-appropriate durable storage: Keychain on tvOS, file under
    /// Application Support on iOS/iPadOS.
    package static func defaultStorage() -> (any CertPinStorage)? {
        #if os(tvOS)
        KeychainCertPinStorage()
        #else
        defaultFile().map(FileCertPinStorage.init)
        #endif
    }

    package static func defaultPins() -> CertPins {
        CertPins(storage: defaultStorage())
    }

    /// Nil only when never pinned: an empty pin is cleared at write time.
    package func pin(host: String) -> String? {
        ensureLoaded()
        return pins.withLock { $0.values[host] }
    }

    package func setPin(host: String, fingerprintHex: String) {
        ensureLoaded()
        pins.withLock { state in
            if fingerprintHex.isEmpty {
                state.values.removeValue(forKey: host)
                state.removed.insert(host)
            } else {
                state.values[host] = fingerprintHex
                state.removed.remove(host)
            }
        }
        persistAsync()
    }

    package func forget(host: String) {
        ensureLoaded()
        let changed = pins.withLock { state -> Bool in
            guard state.values.removeValue(forKey: host) != nil else { return false }
            state.removed.insert(host)
            return true
        }
        if changed {
            persistAsync()
        }
    }

    /// Drains any pending async storage writes; used by persistence tests.
    package func flushForTests() {
        ioQueue.sync {}
    }

    private func ensureLoaded() {
        guard let storage, !pins.withLock(\.loaded) else { return }
        let outcome = storage.loadResult()
        pins.withLock { state in
            guard !state.loaded else { return }
            switch outcome {
            case let .loaded(persisted):
                for (host, pin) in persisted where state.values[host] == nil && !state.removed.contains(host) {
                    state.values[host] = pin
                }
            case .corrupt:
                state.corrupt = true
            case .missing:
                break
            }
            state.loaded = true
        }
    }

    /// Reads the latest in-memory snapshot at save time on the serial `ioQueue`
    /// so concurrent `setPin`/`forget` calls can never overwrite out of order.
    private func persistAsync() {
        guard let storage else { return }
        ioQueue.async {
            self.ensureLoaded()
            let snapshot = self.pins.withLock { ($0.corrupt, $0.values) }
            guard !snapshot.0 else { return }
            storage.save(snapshot.1)
        }
    }
}
