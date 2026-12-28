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

    /// Builds a clean, capped snapshot from paired PCs and their known visible apps.
    package static func makeSnapshot(
        paired: [ConnectionFact],
        screenPcs: [PcScreenFact],
        moonlightAppsByPc: [String: [ScreenAppDto]] = [:],
        desktopName: String,
        artFiles: [String: String] = [:]
    ) -> TVTopShelfSnapshot {
        let screenById = Dictionary(uniqueKeysWithValues: screenPcs.map { ($0.id, $0) })
        let items: [TVTopShelfPC] = paired.prefix(TVTopShelfSnapshot.maxPcs).map { pc in
            let title = pc.name.isEmpty ? pc.address : pc.name
            let mlApps = pc.kind == .moonlight ? (moonlightAppsByPc[pc.id] ?? []) : []
            let apps = appsForPc(
                screenById[pc.id],
                moonlightApps: mlApps,
                pcId: pc.id,
                desktopName: desktopName,
                artFiles: artFiles
            )
            return TVTopShelfPC(id: pc.id, name: title, apps: apps)
        }
        return TVTopShelfSnapshot(pcs: items)
    }

    /// Stable lookup key for `artFiles` passed to `makeSnapshot`.
    package static func artLookupKey(pcId: String, appId: String) -> String {
        "\(pcId)::\(appId)"
    }

    /// Persists the snapshot within the 4 KB budget (progressively dropping
    /// optional `artFile` fields or tail entries if needed); clears if empty.
    @discardableResult
    package static func save(_ snapshot: TVTopShelfSnapshot, to defaults: UserDefaults?) -> Bool {
        guard let defaults else { return false }
        if snapshot.pcs.isEmpty {
            defaults.removeObject(forKey: TVTopShelfSnapshot.defaultsKey)
            return true
        }
        guard let fitted = fittedWithinBudget(snapshot) else { return false }
        defaults.set(fitted.data, forKey: TVTopShelfSnapshot.defaultsKey)
        return true
    }

    /// Ensures `snapshot` encodes to `<= TVTopShelfSnapshot.maxEncodedBytes`
    /// by progressively dropping optional `artFile` fields from the tail first,
    /// then trimming tail entries if names alone exceed 4096 B.
    package static func fittedWithinBudget(
        _ snapshot: TVTopShelfSnapshot
    ) -> (snapshot: TVTopShelfSnapshot, data: Data)? {
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(snapshot), data.count <= TVTopShelfSnapshot.maxEncodedBytes {
            return (snapshot, data)
        }
        var pcs = snapshot.pcs
        for pcIdx in pcs.indices.reversed() {
            var apps = pcs[pcIdx].apps
            for appIdx in apps.indices.reversed() where apps[appIdx].artFile != nil {
                let app = apps[appIdx]
                apps[appIdx] = TVTopShelfApp(id: app.id, name: app.name, kind: app.kind, artFile: nil)
                pcs[pcIdx] = TVTopShelfPC(id: pcs[pcIdx].id, name: pcs[pcIdx].name, apps: apps)
                let candidate = TVTopShelfSnapshot(version: snapshot.version, pcs: pcs)
                if let data = try? encoder.encode(candidate), data.count <= TVTopShelfSnapshot.maxEncodedBytes {
                    return (candidate, data)
                }
            }
        }
        while !pcs.isEmpty {
            if pcs[pcs.count - 1].apps.count > 1 {
                let last = pcs[pcs.count - 1]
                pcs[pcs.count - 1] = TVTopShelfPC(id: last.id, name: last.name, apps: Array(last.apps.dropLast()))
            } else {
                pcs.removeLast()
            }
            let candidate = TVTopShelfSnapshot(version: snapshot.version, pcs: pcs)
            if let data = try? encoder.encode(candidate), data.count <= TVTopShelfSnapshot.maxEncodedBytes {
                return (candidate, data)
            }
        }
        return nil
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
        moonlightApps: [ScreenAppDto],
        pcId: String,
        desktopName: String,
        artFiles: [String: String]
    ) -> [TVTopShelfApp] {
        if let live = screenPc?.state?.apps {
            let visible = live.filter { !$0.hidden }
            if !visible.isEmpty {
                return Array(visible.prefix(TVTopShelfSnapshot.maxAppsPerPc)).map { app in
                    TVTopShelfApp(
                        id: app.id,
                        name: app.kind == "desktop" ? desktopName : app.name,
                        kind: app.kind,
                        artFile: validatedArtFile(artFiles[artLookupKey(pcId: pcId, appId: app.id)])
                    )
                }
            }
        }
        if let remembered = screenPc?.rememberedApps, !remembered.isEmpty {
            return Array(remembered.prefix(TVTopShelfSnapshot.maxAppsPerPc)).map { app in
                TVTopShelfApp(
                    id: app.id,
                    name: app.kind == "desktop" ? desktopName : app.name,
                    kind: app.kind,
                    artFile: validatedArtFile(artFiles[artLookupKey(pcId: pcId, appId: app.id)])
                )
            }
        }
        let visibleMl = moonlightApps.filter { !$0.hidden }
        if !visibleMl.isEmpty {
            return Array(visibleMl.prefix(TVTopShelfSnapshot.maxAppsPerPc)).map { app in
                TVTopShelfApp(
                    id: app.id,
                    name: app.kind == "desktop" ? desktopName : app.name,
                    kind: app.kind,
                    artFile: validatedArtFile(artFiles[artLookupKey(pcId: pcId, appId: app.id)])
                )
            }
        }
        return [TVTopShelfApp(id: ScreenDecisions.desktopAppId, name: desktopName, kind: "desktop")]
    }

    private static func validatedArtFile(_ candidate: String?) -> String? {
        guard let candidate, AppArtworkValidation.isValidTopShelfFilename(candidate) else { return nil }
        return candidate
    }
}
