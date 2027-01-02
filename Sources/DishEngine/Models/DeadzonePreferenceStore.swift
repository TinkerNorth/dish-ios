// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Each pad's dead zones under the desktops' keys: one `deadzone:<slotId>`
/// entry per pad tuned, in their `{"s":…,"t":…}` shape. A pad never tuned
/// reads the defaults, and a value that does not read is nothing stored.
@MainActor
package final class DeadzonePreferenceStore {
    static let keyPrefix = "deadzone:"

    private let defaults: UserDefaults
    private let source: StateSource<[String: DeadzoneSetting]>
    private let corruptSlots: Set<String>

    package var state: [String: DeadzoneSetting] {
        source.state
    }

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        let loaded = Self.read(defaults)
        corruptSlots = loaded.corruptSlots
        source = StateSource(initial: loaded.values)
    }

    package func zones(for slotId: String) -> DeadzoneSetting {
        state[slotId] ?? .defaults
    }

    package func setZones(_ zones: DeadzoneSetting, for slotId: String) {
        guard state[slotId] != zones else { return }
        if !corruptSlots.contains(slotId) {
            defaults.set(zones.storedJson, forKey: Self.keyPrefix + slotId)
        }
        var next = state
        next[slotId] = zones
        source.setState(next)
    }

    package func reset(_ slotId: String) {
        if !corruptSlots.contains(slotId) {
            defaults.removeObject(forKey: Self.keyPrefix + slotId)
        }
        var next = state
        next.removeValue(forKey: slotId)
        source.setState(next)
    }

    private static func read(_ defaults: UserDefaults) -> (values: [String: DeadzoneSetting], corruptSlots: Set<String>) {
        let stored = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix(keyPrefix) }
        var all: [String: DeadzoneSetting] = [:]
        var corrupt: Set<String> = []
        for (key, value) in stored {
            let slotId = String(key.dropFirst(keyPrefix.count))
            if let decoded = DeadzoneSetting(storedJson: value as? String) {
                all[slotId] = decoded
            } else {
                corrupt.insert(slotId)
            }
        }
        return (all, corrupt)
    }
}
