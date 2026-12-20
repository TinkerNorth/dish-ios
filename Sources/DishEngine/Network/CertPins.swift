// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The TOFU pins: each satellite host's SHA-256 certificate fingerprint,
/// pinned on first contact. The TLS delegate reads and writes them on
/// URLSession's queue while the main actor may be migrating one, so in-memory
/// state sits behind a `TrackedLock` and disk persistence runs asynchronously
/// on a dedicated serial `.utility` queue — never holding the lock across file
/// I/O and never blocking `@MainActor`. A nil file keeps them in memory, for tests.
package final class CertPins: Sendable {
    private struct State: Sendable {
        var loaded: Bool
        var values: [String: String]
        var removed: Set<String>
    }

    private let pins: TrackedLock<State>
    private let file: URL?
    private let ioQueue = DispatchQueue(label: "com.tinkernorth.dish.certpins.io", qos: .utility)

    package init(file: URL?) {
        self.file = file
        pins = TrackedLock(State(loaded: file == nil, values: [:], removed: []), "connection.pins")
        if file != nil {
            ioQueue.async {
                self.ensureLoaded()
            }
        }
    }

    /// `Application Support/Dish/cert-pins.json` in the app's container.
    package static func defaultFile() -> URL? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return base?.appendingPathComponent("Dish", isDirectory: true).appendingPathComponent("cert-pins.json")
    }

    /// Nil only when never pinned: an empty pin is cleared at write time.
    func pin(host: String) -> String? {
        ensureLoaded()
        return pins.withLock { $0.values[host] }
    }

    func setPin(host: String, fingerprintHex: String) {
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

    func forget(host: String) {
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

    /// Drains any pending async disk writes; used by persistence tests.
    func flushForTests() {
        ioQueue.sync {}
    }

    private func ensureLoaded() {
        guard let file, !pins.withLock(\.loaded) else { return }
        let disk = Self.load(file)
        pins.withLock { state in
            guard !state.loaded else { return }
            for (host, pin) in disk where state.values[host] == nil && !state.removed.contains(host) {
                state.values[host] = pin
            }
            state.loaded = true
        }
    }

    /// Reads the latest in-memory snapshot at save time on the serial `ioQueue`
    /// so concurrent `setPin`/`forget` calls can never overwrite disk out of order.
    private func persistAsync() {
        guard let file else { return }
        ioQueue.async {
            let latest = self.pins.withLock(\.values)
            Self.save(latest, to: file)
        }
    }

    private static func load(_ file: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: file),
              let pins = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return pins
    }

    /// Best-effort: a pin that fails to persist is pinned again on the next
    /// launch's first contact.
    private static func save(_ pins: [String: String], to file: URL) {
        guard let data = try? JSONEncoder().encode(pins) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
