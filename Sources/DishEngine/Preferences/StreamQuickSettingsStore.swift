// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Persists per-PC `StreamQuickSettings` (D-101 6 controls + quiet protocol
/// override) in compact JSON under `UserDefaults`, well within tvOS's 500 KB cap.
@MainActor
package final class StreamQuickSettingsStore {
    package static let storageKey = "stream_quick_settings_v1"

    private let defaults: UserDefaults
    private let source: StateSource<[String: StreamQuickSettings]>

    package var byPcId: [String: StreamQuickSettings] {
        source.state
    }

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        let initial: [String: StreamQuickSettings] = if let data = defaults.data(forKey: Self.storageKey),
                                                        let decoded = try? JSONDecoder().decode(
                                                            [String: StreamQuickSettings].self,
                                                            from: data
                                                        )
        {
            decoded
        } else {
            [:]
        }
        source = StateSource(initial: initial)
    }

    package func settings(for pcId: String) -> StreamQuickSettings {
        source.state[pcId] ?? .defaults
    }

    package func update(for pcId: String, _ mutate: (inout StreamQuickSettings) -> Void) {
        var current = settings(for: pcId)
        mutate(&current)
        guard current != settings(for: pcId) else { return }
        source.updateState { existing in
            var next = existing
            if current == .defaults {
                next.removeValue(forKey: pcId)
            } else {
                next[pcId] = current
            }
            return next
        }
        persist()
    }

    package func reset(for pcId: String) {
        guard source.state[pcId] != nil else { return }
        source.updateState { existing in
            var next = existing
            next.removeValue(forKey: pcId)
            return next
        }
        persist()
    }

    package func remove(for pcId: String) {
        reset(for: pcId)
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
