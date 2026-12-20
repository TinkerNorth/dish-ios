// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The copy of the database the app was built with: dbVersion 1, the files
// under `Resources/controllers-v1`, byte for byte as dish-website publishes
// them. A client never edits its copy; a newer one comes from the website.

import Foundation

package enum BundledControllerDb {
    package static let folder = "controllers-v1"

    /// Reads only the small bundled `manifest.json` without loading or parsing
    /// `controllers.json` (~370 KB). Returns 0 if missing or invalid.
    package static func manifestVersion(in bundle: Bundle = .module) -> Int {
        guard let root = bundle.resourceURL?.appendingPathComponent(folder, isDirectory: true),
              let body = try? Data(contentsOf: root.appendingPathComponent(ControllerDbFiles.manifest)),
              case let .success(manifest) = decodeControllerDbManifest(body) else { return 0 }
        return manifest.dbVersion
    }

    /// Every file of the bundled version by its published path, the manifest
    /// among them; empty in a bundle that carries none.
    package static func files(in bundle: Bundle = .module, locales: Set<String>? = nil) -> [String: Data] {
        guard let root = bundle.resourceURL?.appendingPathComponent(folder, isDirectory: true) else { return [:] }
        let selectedLocales: [String] = if let locales {
            ControllerStrings.locales.filter { locales.contains($0) || $0 == ControllerStrings.fallbackLocale }
        } else {
            ControllerStrings.locales
        }
        let paths = [ControllerDbFiles.manifest, ControllerDbFiles.controllers] + selectedLocales.map(ControllerDbFiles.strings)
        var files: [String: Data] = [:]
        for path in paths {
            files[path] = try? Data(contentsOf: root.appendingPathComponent(path))
        }
        return files
    }

    /// The bundled set, verified against its own manifest; nil only for a
    /// build that shipped a broken copy, which the tests refuse.
    package static func load(in bundle: Bundle = .module, locales: Set<String>? = nil) -> ControllerDbSet? {
        let files = files(in: bundle, locales: locales)
        guard let body = files[ControllerDbFiles.manifest],
              case let .success(manifest) = decodeControllerDbManifest(body) else { return nil }
        return verifiedControllerDbSet(manifest: manifest, files: files, locales: locales)
    }
}
