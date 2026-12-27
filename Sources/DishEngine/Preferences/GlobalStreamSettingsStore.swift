// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Persists Tier 1 Global `StreamQuickSettings` (`D-103`) per Dish device in
/// compact JSON under `UserDefaults`. Every knob defaults to `Auto`.
@MainActor
package final class GlobalStreamSettingsStore {
    package static let storageKey = "global_stream_settings_v1"

    private let defaults: UserDefaults
    private let source: StateSource<StreamQuickSettings>

    package var settings: StreamQuickSettings {
        source.state
    }

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        let initial: StreamQuickSettings = if let data = defaults.data(forKey: Self.storageKey),
                                              let decoded = try? JSONDecoder().decode(StreamQuickSettings.self, from: data)
        {
            decoded
        } else {
            .defaults
        }
        source = StateSource(initial: initial)
    }

    package func update(_ mutate: (inout StreamQuickSettings) -> Void) {
        var next = source.state
        mutate(&next)
        guard next != source.state else { return }
        source.updateState { _ in next }
        persist()
    }

    package func reset() {
        guard source.state != .defaults else { return }
        source.updateState { _ in .defaults }
        defaults.removeObject(forKey: Self.storageKey)
    }

    private func persist() {
        if source.state == .defaults {
            defaults.removeObject(forKey: Self.storageKey)
            return
        }
        if let encoded = try? JSONEncoder().encode(source.state) {
            defaults.set(encoded, forKey: Self.storageKey)
        }
    }
}
