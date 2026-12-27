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

    package var sparseByPcId: [String: SparseStreamSettings] {
        source.state
    }

    /// Backwards-compatible resolved view of per-PC overrides onto `.defaults`.
    package var byPcId: [String: StreamQuickSettings] {
        source.state.mapValues { $0.applying(onto: .defaults) }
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

    package func sparseSettings(for pcId: String) -> SparseStreamSettings {
        source.state[pcId] ?? .empty
    }

    package func hasCustomOverrides(for pcId: String) -> Bool {
        !(source.state[pcId]?.isEmpty ?? true)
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

    package func resetKnob(_ knob: StreamSettingKnob, for pcId: String) {
        updateSparse(for: pcId) { $0.resetKnob(knob) }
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
