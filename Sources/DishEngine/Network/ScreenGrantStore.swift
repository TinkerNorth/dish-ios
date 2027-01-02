// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Observation

/// One app remembered for a PC so its play card & library show live tiles on cold
/// start while connecting or not connected (`D-91`, `D-104`). Compact optional
/// metadata stays tiny inside tvOS's 500 KB `UserDefaults` ceiling.
package struct RememberedScreenApp: Codable, Equatable, Sendable, Identifiable {
    package let id: String
    package let kind: String
    package let name: String
    package let source: String?
    package let hasArt: Bool
    package let artEtag: String?
    package let lastPlayed: Double?
    package let playtimeMinutes: Int?
    package let hdrSupported: Bool

    package init(
        id: String,
        kind: String,
        name: String,
        source: String? = nil,
        hasArt: Bool = false,
        artEtag: String? = nil,
        lastPlayed: Double? = nil,
        playtimeMinutes: Int? = nil,
        hdrSupported: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.source = source
        self.hasArt = hasArt
        self.artEtag = artEtag
        self.lastPlayed = lastPlayed
        self.playtimeMinutes = playtimeMinutes
        self.hdrSupported = hdrSupported
    }

    package init(_ dto: ScreenAppDto) {
        id = dto.id
        kind = dto.kind
        name = dto.name
        source = dto.source
        hasArt = dto.hasArtwork(for: .cover)
        artEtag = dto.artworkEtag(for: .cover)
        lastPlayed = dto.lastPlayed
        playtimeMinutes = dto.playtimeMinutes
        hdrSupported = dto.hdrSupported
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, source, hasArt, artEtag, lastPlayed, playtimeMinutes, hdrSupported
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(String.self, forKey: .kind)
        name = try container.decode(String.self, forKey: .name)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        hasArt = try container.decodeIfPresent(Bool.self, forKey: .hasArt) ?? false
        artEtag = try container.decodeIfPresent(String.self, forKey: .artEtag)
        lastPlayed = try container.decodeIfPresent(Double.self, forKey: .lastPlayed)
        playtimeMinutes = try container.decodeIfPresent(Int.self, forKey: .playtimeMinutes)
        hdrSupported = try container.decodeIfPresent(Bool.self, forKey: .hdrSupported) ?? false
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(source, forKey: .source)
        if hasArt {
            try container.encode(hasArt, forKey: .hasArt)
        }
        try container.encodeIfPresent(artEtag, forKey: .artEtag)
        try container.encodeIfPresent(lastPlayed, forKey: .lastPlayed)
        try container.encodeIfPresent(playtimeMinutes, forKey: .playtimeMinutes)
        if hdrSupported {
            try container.encode(hdrSupported, forKey: .hdrSupported)
        }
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
    @ObservationIgnored private var corruptOnDisk = false
    package private(set) var grants: [String: RememberedScreenGrant]
    /// PCs that had a Play card at launch or gained one during this run; stays
    /// non-empty for the PC even if the PC later revokes `screen`, so the card
    /// never vanishes under the user while Dish stays open.
    package private(set) var shownThisRun: Set<String>

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        switch PersistedJsonStore.loadData([String: RememberedScreenGrant].self, from: defaults, forKey: Self.defaultsKey) {
        case let .loaded(loaded):
            grants = loaded
            shownThisRun = Set(loaded.filter(\.value.granted).keys)
        case .missing:
            grants = [:]
            shownThisRun = []
        case .corrupt:
            corruptOnDisk = true
            grants = [:]
            shownThisRun = []
        }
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

    /// Updates the PC's remembered app list from a `GET / POST /api/screen` response,
    /// filtering out hidden apps so they are never persisted into offline storage.
    package func recordApps(_ apps: [ScreenAppDto], for serverId: String) {
        let mapped = apps.filter { !$0.hidden }.map(RememberedScreenApp.init)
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
        guard !corruptOnDisk, let data = try? JSONEncoder().encode(grants) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
