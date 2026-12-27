// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// One quick-launch playable app serialized for the tvOS Top Shelf extension.
/// Contains strictly non-sensitive display names, identifiers, and an optional
/// App Group cache thumbnail filename (zero secrets).
package struct TVTopShelfApp: Codable, Equatable, Sendable, Identifiable {
    package let id: String
    package let name: String
    package let kind: String
    package let artFile: String?

    package init(id: String, name: String, kind: String, artFile: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.artFile = artFile
    }
}

/// One paired PC serialized for the tvOS Top Shelf extension (zero keys/secrets).
package struct TVTopShelfPC: Codable, Equatable, Sendable, Identifiable {
    package let id: String
    package let name: String
    package let apps: [TVTopShelfApp]

    package init(id: String, name: String, apps: [TVTopShelfApp]) {
        self.id = id
        self.name = name
        self.apps = apps
    }
}

/// Compact `< 4 KB` shared Top Shelf snapshot persisted in the App Group
/// `UserDefaults(suiteName: "group.com.tinkernorth.dish")` for `DishTVTopShelf`.
package struct TVTopShelfSnapshot: Codable, Equatable, Sendable {
    package static let currentVersion = 1
    package static let appGroupIdentifier = "group.com.tinkernorth.dish"
    package static let defaultsKey = "dish.tv.topshelf.snapshot.v1"
    package static let maxPcs = 6
    package static let maxAppsPerPc = 4
    package static let maxEncodedBytes = 4096

    package let version: Int
    package let pcs: [TVTopShelfPC]

    package init(version: Int = currentVersion, pcs: [TVTopShelfPC]) {
        self.version = version
        self.pcs = pcs
    }

    /// Builds a `dish://play/<pcId>/<appId>` deep-link URL for Top Shelf Play.
    package static func playURL(pcId: String, appId: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encodedPc = pcId.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedApp = appId.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "dish://play/\(encodedPc)/\(encodedApp)")
    }

    /// Builds a `dish://app/<pcId>/<appId>` deep-link URL for Top Shelf details.
    package static func appURL(pcId: String, appId: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encodedPc = pcId.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedApp = appId.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "dish://app/\(encodedPc)/\(encodedApp)")
    }

    /// Builds a `dish://pc/<pcId>` deep-link URL for Top Shelf item display.
    package static func displayURL(pcId: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encodedPc = pcId.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "dish://pc/\(encodedPc)")
    }

    /// Shared App Group directory holding downsampled JPEG/PNG thumbnails for Top Shelf.
    package static func sharedArtworkDirectory(fileManager: FileManager = .default) -> URL? {
        fileManager
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appendingPathComponent("Library/Caches/TopShelfArt", isDirectory: true)
    }
}

/// Reads and writes `TVTopShelfSnapshot` inside App Group `UserDefaults` with
/// graceful fallback when running unsigned (no App Group entitlement).
package enum TVTopShelfStore {

    /// Builds a clean, capped snapshot from paired PCs and their known apps.
    package static func makeSnapshot(
        paired: [ConnectionFact],
        screenPcs: [PcScreenFact],
        desktopName: String,
        artFiles: [String: String] = [:]
    ) -> TVTopShelfSnapshot {
        let screenById = Dictionary(uniqueKeysWithValues: screenPcs.map { ($0.id, $0) })
        let items: [TVTopShelfPC] = paired.prefix(TVTopShelfSnapshot.maxPcs).map { pc in
            let title = pc.name.isEmpty ? pc.address : pc.name
            let apps = appsForPc(screenById[pc.id], pcId: pc.id, desktopName: desktopName, artFiles: artFiles)
            return TVTopShelfPC(id: pc.id, name: title, apps: apps)
        }
        return TVTopShelfSnapshot(pcs: items)
    }

    /// Stable lookup key for `artFiles` passed to `makeSnapshot`.
    package static func artLookupKey(pcId: String, appId: String) -> String {
        "\(pcId)::\(appId)"
    }

    /// Persists the snapshot if it encodes within the 4 KB budget; clears if empty.
    @discardableResult
    package static func save(_ snapshot: TVTopShelfSnapshot, to defaults: UserDefaults?) -> Bool {
        guard let defaults else { return false }
        if snapshot.pcs.isEmpty {
            defaults.removeObject(forKey: TVTopShelfSnapshot.defaultsKey)
            return true
        }
        guard let data = try? JSONEncoder().encode(snapshot),
              data.count <= TVTopShelfSnapshot.maxEncodedBytes else { return false }
        defaults.set(data, forKey: TVTopShelfSnapshot.defaultsKey)
        return true
    }

    /// Loads the latest valid snapshot, or nil when unpaired/empty/corrupt.
    package static func load(from defaults: UserDefaults?) -> TVTopShelfSnapshot? {
        guard let defaults,
              let data = defaults.data(forKey: TVTopShelfSnapshot.defaultsKey),
              let snapshot = try? JSONDecoder().decode(TVTopShelfSnapshot.self, from: data),
              snapshot.version == TVTopShelfSnapshot.currentVersion,
              !snapshot.pcs.isEmpty else { return nil }
        return snapshot
    }

    private static func appsForPc(
        _ screenPc: PcScreenFact?,
        pcId: String,
        desktopName: String,
        artFiles: [String: String]
    ) -> [TVTopShelfApp] {
        if let live = screenPc?.state?.apps, !live.isEmpty {
            return Array(live.prefix(TVTopShelfSnapshot.maxAppsPerPc)).map { app in
                TVTopShelfApp(
                    id: app.id,
                    name: app.kind == "desktop" ? desktopName : app.name,
                    kind: app.kind,
                    artFile: artFiles[artLookupKey(pcId: pcId, appId: app.id)]
                )
            }
        }
        if let remembered = screenPc?.rememberedApps, !remembered.isEmpty {
            return Array(remembered.prefix(TVTopShelfSnapshot.maxAppsPerPc)).map { app in
                TVTopShelfApp(
                    id: app.id,
                    name: app.kind == "desktop" ? desktopName : app.name,
                    kind: app.kind,
                    artFile: artFiles[artLookupKey(pcId: pcId, appId: app.id)]
                )
            }
        }
        return [TVTopShelfApp(id: ScreenDecisions.desktopAppId, name: desktopName, kind: "desktop")]
    }
}
