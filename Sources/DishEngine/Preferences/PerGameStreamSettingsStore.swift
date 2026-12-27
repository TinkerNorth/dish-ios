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

    package var allEntries: [String: SparseStreamSettings] {
        source.state
    }

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        let initial: [String: SparseStreamSettings] = if let data = defaults.data(forKey: Self.storageKey),
                                                         let decoded = try? JSONDecoder().decode(
                                                             [String: SparseStreamSettings].self,
                                                             from: data
                                                         )
        {
            decoded.filter { !$0.value.isEmpty }
        } else {
            [:]
        }
        source = StateSource(initial: initial)
    }

    package static func storageKey(pcId: String, appId: String) -> String {
        "\(pcId)::\(appId)"
    }

    package func sparseSettings(for pcId: String, appId: String) -> SparseStreamSettings {
        source.state[Self.storageKey(pcId: pcId, appId: appId)] ?? .empty
    }

    package func hasCustomOverrides(for pcId: String, appId: String) -> Bool {
        !(source.state[Self.storageKey(pcId: pcId, appId: appId)]?.isEmpty ?? true)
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

    package func resetKnob(_ knob: StreamSettingKnob, for pcId: String, appId: String) {
        updateSparse(for: pcId, appId: appId) { $0.resetKnob(knob) }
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

    private func persist() {
        if source.state.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
            return
        }
        if let encoded = try? JSONEncoder().encode(source.state) {
            defaults.set(encoded, forKey: Self.storageKey)
        }
    }
}
