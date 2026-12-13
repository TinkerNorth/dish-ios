// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Observation

/// Persists user-assigned custom names for controllers, keyed by `slotId`.
/// An empty or blank name restores the controller's hardware name.
@MainActor
@Observable
package final class ControllerNameStore {
    private static let key = "controller_custom_names"

    package private(set) var names: [String: String]
    @ObservationIgnored private let defaults: UserDefaults?

    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        names = defaults?.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    package func name(for slotId: String) -> String? {
        guard let stored = names[slotId], !stored.isEmpty else { return nil }
        return stored
    }

    package func setName(_ raw: String, for slotId: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            names.removeValue(forKey: slotId)
        } else {
            names[slotId] = trimmed
        }
        defaults?.set(names, forKey: Self.key)
    }
}
