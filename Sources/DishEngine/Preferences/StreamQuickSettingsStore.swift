// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Persists Tier 2 sparse Per-PC overrides (`D-101`, `D-103`) in compact JSON
/// under `UserDefaults`, seamlessly decoding legacy flat `StreamQuickSettings`
/// entries while staying far under tvOS's 500 KB cap.
@MainActor
package final class StreamQuickSettingsStore {
    package static let storageKey = "stream_quick_settings_v1"

    private let defaults: UserDefaults
    private let source: StateSource<[String: SparseStreamSettings]>
    private let corruptOnDisk: Bool

    package var sparseByPcId: [String: SparseStreamSettings] {
        source.state
    }

    /// Backwards-compatible resolved view of per-PC overrides onto `.defaults`.
    package var byPcId: [String: StreamQuickSettings] {
        source.state.mapValues { $0.applying(onto: .defaults) }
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

    package func sparseSettings(for pcId: String) -> SparseStreamSettings {
        source.state[pcId] ?? .empty
    }

    /// Resolved settings applying per-PC overrides onto `base` (defaults to `.defaults`).
    package func settings(for pcId: String, inheriting base: StreamQuickSettings = .defaults) -> StreamQuickSettings {
        sparseSettings(for: pcId).applying(onto: base)
    }

    package func updateSparse(for pcId: String, _ mutate: (inout SparseStreamSettings) -> Void) {
        var next = sparseSettings(for: pcId)
        mutate(&next)
        guard next != sparseSettings(for: pcId) else { return }
        source.updateState { existing in
            var copy = existing
            if next.isEmpty {
                copy.removeValue(forKey: pcId)
            } else {
                copy[pcId] = next
            }
            return copy
        }
        persist()
    }

    package func update(for pcId: String, inheriting base: StreamQuickSettings = .defaults, _ mutate: (inout StreamQuickSettings) -> Void) {
        let current = settings(for: pcId, inheriting: base)
        var target = current
        mutate(&target)
        guard target != current else { return }
        let delta = SparseStreamSettings.diff(from: base, to: target)
        updateSparse(for: pcId) { $0 = delta }
    }

    package func reset(for pcId: String) {
        guard source.state[pcId] != nil else { return }
        source.updateState { existing in
            var copy = existing
            copy.removeValue(forKey: pcId)
            return copy
        }
        persist()
    }

    package func remove(for pcId: String) {
        reset(for: pcId)
    }

    package func migratePcId(from oldId: String, to newId: String) {
        guard oldId != newId, let existing = source.state[oldId] else { return }
        source.updateState { current in
            var copy = current
            copy.removeValue(forKey: oldId)
            if copy[newId] == nil {
                copy[newId] = existing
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
