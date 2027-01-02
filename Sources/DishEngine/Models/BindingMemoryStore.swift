// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Observation

/// A pad's standing binding to a satellite, as kept across restarts: the
/// satellite's remembered id (its machine id). dish-mac also keeps the pick
/// in the record; here the pick is the pad's own, under
/// `emulated_type_preferences`, so a record has one truth to read.
struct RememberedSatelliteBinding: Equatable, Codable {
    var slotId: String
    var satelliteId: String
}

/// The satellite bindings under `wifi_binding_list`, one record per pad.
/// Cached in memory after the first read so repeated lookups never re-decode
/// JSON from `UserDefaults`; writes update both the cache and defaults.
@MainActor
@Observable
final class BindingMemoryStore {
    static let bindingsKey = "wifi_binding_list"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var corruptOnDisk = false
    private var cached: [RememberedSatelliteBinding]?

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func bindings() -> [RememberedSatelliteBinding] {
        if let cached {
            return cached
        }
        let decoded: [RememberedSatelliteBinding]
        switch PersistedJsonStore.loadData([RememberedSatelliteBinding].self, from: defaults, forKey: Self.bindingsKey) {
        case let .loaded(list):
            decoded = list
        case .missing:
            decoded = []
        case .corrupt:
            corruptOnDisk = true
            decoded = []
        }
        cached = decoded
        return decoded
    }

    /// The pad's record, replacing whatever it had.
    func remember(_ binding: RememberedSatelliteBinding) {
        let updated = bindings().filter { $0.slotId != binding.slotId } + [binding]
        write(updated)
    }

    func forget(slotId: String) {
        let current = bindings()
        let updated = current.filter { $0.slotId != slotId }
        guard updated.count != current.count else { return }
        write(updated)
    }

    func forgetSatellite(_ satelliteId: String) {
        let current = bindings()
        let updated = current.filter { $0.satelliteId != satelliteId }
        guard updated.count != current.count else { return }
        write(updated)
    }

    func migrateSatellite(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        let current = bindings()
        var changed = false
        let updated = current.map { binding -> RememberedSatelliteBinding in
            guard binding.satelliteId == oldId else { return binding }
            changed = true
            return RememberedSatelliteBinding(slotId: binding.slotId, satelliteId: newId)
        }
        guard changed else { return }
        write(updated)
    }

    private func write(_ bindings: [RememberedSatelliteBinding]) {
        cached = bindings
        guard !corruptOnDisk else { return }
        defaults.set(try? JSONEncoder().encode(bindings), forKey: Self.bindingsKey)
    }
}
