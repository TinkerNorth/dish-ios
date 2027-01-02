// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Persists Tier 3 sparse Per-Game / Per-App stream overrides (`D-103`) keyed by
/// `(pcId, appId)` in compact JSON under `UserDefaults`, pruning empty entries
/// so tvOS stays far below Apple's 500 KB `UserDefaults` cap.
@MainActor
package final class PerGameStreamSettingsStore {
    package static let storageKey = "per_game_stream_settings_v1"

    private let defaults: UserDefaults
    private let source: StateSource<[String: SparseStreamSettings]>
    private let corruptOnDisk: Bool

    package var allEntries: [String: SparseStreamSettings] {
        source.state
    }

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        switch PersistedJsonStore.loadData([String: SparseStreamSettings].self, from: defaults, forKey: Self.storageKey) {
        case let .loaded(decoded):
            corruptOnDisk = false
            source = StateSource(initial: decoded.filter { !$0.value.isEmpty })
        case .missing:
            corruptOnDisk = false
            source = StateSource(initial: [:])
        case .corrupt:
            corruptOnDisk = true
            source = StateSource(initial: [:])
        }
    }

    package static func storageKey(pcId: String, appId: String) -> String {
        "\(pcId)::\(appId)"
    }

    package func sparseSettings(for pcId: String, appId: String) -> SparseStreamSettings {
        source.state[Self.storageKey(pcId: pcId, appId: appId)] ?? .empty
    }

    package func customAppIds(for pcId: String) -> Set<String> {
        let prefix = "\(pcId)::"
        var out: Set<String> = []
        for (key, value) in source.state where key.hasPrefix(prefix) && !value.isEmpty {
            out.insert(String(key.dropFirst(prefix.count)))
        }
        return out
    }

    package func updateSparse(for pcId: String, appId: String, _ mutate: (inout SparseStreamSettings) -> Void) {
        let key = Self.storageKey(pcId: pcId, appId: appId)
        var next = source.state[key] ?? .empty
        mutate(&next)
        guard next != (source.state[key] ?? .empty) else { return }
        source.updateState { existing in
            var copy = existing
            if next.isEmpty {
                copy.removeValue(forKey: key)
            } else {
                copy[key] = next
            }
            return copy
        }
        persist()
    }

    package func reset(for pcId: String, appId: String) {
        let key = Self.storageKey(pcId: pcId, appId: appId)
        guard source.state[key] != nil else { return }
        source.updateState { existing in
            var copy = existing
            copy.removeValue(forKey: key)
            return copy
        }
        persist()
    }

    package func removeAll(forPcId pcId: String) {
        let prefix = "\(pcId)::"
        let hasAny = source.state.keys.contains { $0.hasPrefix(prefix) }
        guard hasAny else { return }
        source.updateState { existing in
            existing.filter { !$0.key.hasPrefix(prefix) }
        }
        persist()
    }

    package func migratePcId(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        let oldPrefix = "\(oldId)::"
        let entries = source.state.filter { $0.key.hasPrefix(oldPrefix) }
        guard !entries.isEmpty else { return }
        source.updateState { existing in
            var copy = existing
            for (key, value) in entries {
                let appId = String(key.dropFirst(oldPrefix.count))
                let newKey = Self.storageKey(pcId: newId, appId: appId)
                copy.removeValue(forKey: key)
                if copy[newKey] == nil {
                    copy[newKey] = value
                }
            }
            return copy
        }
        persist()
    }

    private func persist() {
        guard !corruptOnDisk else { return }
        if source.state.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
            return
        }
        if let encoded = try? JSONEncoder().encode(source.state) {
            defaults.set(encoded, forKey: Self.storageKey)
        }
    }
}
