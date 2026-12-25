// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Observation

/// One app remembered for a PC so its play card shows live tiles on cold start
/// while connecting or not connected (D-91).
package struct RememberedScreenApp: Codable, Equatable, Sendable, Identifiable {
    package let id: String
    package let kind: String
    package let name: String

    package init(id: String, kind: String, name: String) {
        self.id = id
        self.kind = kind
        self.name = name
    }

    package init(_ dto: ScreenAppDto) {
        id = dto.id
        kind = dto.kind
        name = dto.name
    }
}

/// Persisted per-PC screen grant memory (`UserDefaults`, keyed by stable PC id).
/// A PC whose last answer granted its screen keeps its Play card across starts
/// of Dish, with its remembered apps ready while connecting (D-91).
package struct RememberedScreenGrant: Codable, Equatable, Sendable {
    package var granted: Bool
    package var apps: [RememberedScreenApp]

    package init(granted: Bool, apps: [RememberedScreenApp] = []) {
        self.granted = granted
        self.apps = apps
    }
}

/// Persists `RememberedScreenGrant` per PC id in `UserDefaults`, while keeping
/// `shownThisRun` in memory so a PC that refused its screen stays visible on
/// Home until Dish restarts, then disappears on next launch (D-91).
@MainActor
@Observable
package final class ScreenGrantStore {
    private static let defaultsKey = "screen_grants_v1"

    @ObservationIgnored private let defaults: UserDefaults
    package private(set) var grants: [String: RememberedScreenGrant]
    /// PCs that had a Play card at launch or gained one during this run; stays
    /// non-empty for the PC even if the PC later revokes `screen`, so the card
    /// never vanishes under the user while Dish stays open.
    package private(set) var shownThisRun: Set<String>

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        let loaded = Self.load(from: defaults)
        grants = loaded
        shownThisRun = Set(loaded.filter(\.value.granted).keys)
    }

    /// Records the PC's latest grant verdict from `PUT /api/connections` or reconcile.
    package func recordGrant(_ granted: Bool, for serverId: String) {
        var entry = grants[serverId] ?? RememberedScreenGrant(granted: granted)
        let changed = entry.granted != granted || grants[serverId] == nil
        entry.granted = granted
        if granted {
            shownThisRun.insert(serverId)
        }
        guard changed else { return }
        grants[serverId] = entry
        persist()
    }

    /// Updates the PC's remembered app list from a `GET / POST /api/screen` response.
    package func recordApps(_ apps: [ScreenAppDto], for serverId: String) {
        let mapped = apps.map(RememberedScreenApp.init)
        var entry = grants[serverId] ?? RememberedScreenGrant(granted: true)
        guard entry.apps != mapped || !entry.granted else { return }
        entry.granted = true
        entry.apps = mapped
        shownThisRun.insert(serverId)
        grants[serverId] = entry
        persist()
    }

    /// Whether `serverId` should show a Play card on Home during this run.
    package func showsPlayCard(for serverId: String) -> Bool {
        shownThisRun.contains(serverId) || grants[serverId]?.granted == true
    }

    package func rememberedApps(for serverId: String) -> [RememberedScreenApp] {
        grants[serverId]?.apps ?? []
    }

    package func forget(_ serverId: String) {
        shownThisRun.remove(serverId)
        guard grants.removeValue(forKey: serverId) != nil else { return }
        persist()
    }

    package func migrate(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        if shownThisRun.remove(oldId) != nil {
            shownThisRun.insert(newId)
        }
        if let entry = grants.removeValue(forKey: oldId) {
            grants[newId] = entry
            persist()
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(grants) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    private static func load(from defaults: UserDefaults) -> [String: RememberedScreenGrant] {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: RememberedScreenGrant].self, from: data) else
        {
            return [:]
        }
        return decoded
    }
}
