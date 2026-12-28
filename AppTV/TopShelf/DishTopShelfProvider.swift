// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import TVServices

/// Lightweight Top Shelf extension reading the shared `< 4 KB` paired PCs &
/// recent playable apps snapshot from App Group `UserDefaults(suiteName:
/// "group.com.tinkernorth.dish")` with zero engine overhead and clean static
/// brand-banner fallback (`nil`) whenever unpaired or unsigned (`D-97`).
final class DishTopShelfProvider: TVTopShelfContentProvider {
    private static let appGroupIdentifier = "group.com.tinkernorth.dish"
    private static let snapshotKey = "dish.tv.topshelf.snapshot.v1"

    private struct Snapshot: Decodable {
        let version: Int
        let pcs: [HostEntry]
    }

    private struct HostEntry: Decodable {
        let id: String
        let name: String
        let apps: [AppEntry]
    }

    private struct AppEntry: Decodable {
        let id: String
        let name: String
        let kind: String
        let artFile: String?
    }

    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        completionHandler(buildContent())
    }

    private func buildContent() -> (any TVTopShelfContent)? {
        guard let defaults = UserDefaults(suiteName: Self.appGroupIdentifier),
              let data = defaults.data(forKey: Self.snapshotKey),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.version == 1,
              !snapshot.pcs.isEmpty else
        {
            return nil
        }
        let sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = snapshot.pcs.compactMap(makeSection)
        guard !sections.isEmpty else { return nil }
        return TVTopShelfSectionedContent(sections: sections)
    }

    private func makeSection(for host: HostEntry) -> TVTopShelfItemCollection<TVTopShelfSectionedItem>? {
        let items: [TVTopShelfSectionedItem] = host.apps.compactMap { app in
            makeItem(host: host, app: app)
        }
        guard !items.isEmpty else { return nil }
        let collection = TVTopShelfItemCollection(items: items)
        collection.title = host.name
        return collection
    }

    private func makeItem(host: HostEntry, app: AppEntry) -> TVTopShelfSectionedItem? {
        guard let playURL = Self.playURL(pcId: host.id, appId: app.id) else { return nil }
        let item = TVTopShelfSectionedItem(identifier: "\(host.id)::\(app.id)")
        item.title = "\(app.name) · \(host.name)"
        let isWidescreen = app.kind == "desktop" || app.kind == "launcher"
        item.imageShape = isWidescreen ? .hdtv : .poster
        if let artURL = Self.artworkURL(artFile: app.artFile) {
            item.setImageURL(artURL, for: .screenScale1x)
            item.setImageURL(artURL, for: .screenScale2x)
        }
        item.playAction = TVTopShelfAction(url: playURL)
        if let appURL = Self.appURL(pcId: host.id, appId: app.id) {
            item.displayAction = TVTopShelfAction(url: appURL)
        } else if let displayURL = Self.displayURL(pcId: host.id) {
            item.displayAction = TVTopShelfAction(url: displayURL)
        }
        return item
    }

    private static func artworkURL(artFile: String?) -> URL? {
        guard let artFile, isValidArtFilename(artFile),
              let dir = FileManager.default
                  .containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
                  .appendingPathComponent("Library/Caches/TopShelfArt", isDirectory: true) else { return nil }
        let fileURL = dir.appendingPathComponent(artFile)
        return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
    }

    /// Strict `^[0-9a-fA-F]{16,64}\.jpg$` check preventing path traversal or non-JPEG files.
    private static func isValidArtFilename(_ filename: String) -> Bool {
        guard filename.hasSuffix(".jpg") else { return false }
        let stem = filename.dropLast(4)
        guard stem.count >= 16, stem.count <= 64 else { return false }
        return stem.utf8.allSatisfy { byte in
            (0x30 ... 0x39).contains(byte)
                || (0x41 ... 0x46).contains(byte)
                || (0x61 ... 0x66).contains(byte)
        }
    }

    private static func appURL(pcId: String, appId: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encodedPc = pcId.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedApp = appId.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "dish://app/\(encodedPc)/\(encodedApp)")
    }

    private static func playURL(pcId: String, appId: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encodedPc = pcId.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedApp = appId.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "dish://play/\(encodedPc)/\(encodedApp)")
    }

    private static func displayURL(pcId: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encodedPc = pcId.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "dish://pc/\(encodedPc)")
    }
}
