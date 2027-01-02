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
    private let corruptOnDisk: Bool

    package var settings: StreamQuickSettings {
        source.state
    }

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        switch PersistedJsonStore.loadData(StreamQuickSettings.self, from: defaults, forKey: Self.storageKey) {
        case let .loaded(decoded):
            corruptOnDisk = false
            source = StateSource(initial: decoded)
        case .missing:
            corruptOnDisk = false
            source = StateSource(initial: .defaults)
        case .corrupt:
            corruptOnDisk = true
            source = StateSource(initial: .defaults)
        }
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
        guard !corruptOnDisk else { return }
        defaults.removeObject(forKey: Self.storageKey)
    }

    private func persist() {
        guard !corruptOnDisk else { return }
        if source.state == .defaults {
            defaults.removeObject(forKey: Self.storageKey)
            return
        }
        if let encoded = try? JSONEncoder().encode(source.state) {
            defaults.set(encoded, forKey: Self.storageKey)
        }
    }
}
