// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Outcome of loading a persisted JSON or structured `UserDefaults` / file blob (`X-15`).
/// `.corrupt` signals that bytes already exist on disk and could not be decoded, so
/// callers MUST preserve the raw blob instead of overwriting it on startup, read,
/// migration, or unrelated saves.
package enum PersistedJsonLoad<Value> {
    case missing
    case loaded(Value)
    case corrupt
}

package enum PersistedJsonStore {
    package static func loadData<Value: Decodable>(
        _ type: Value.Type,
        from defaults: UserDefaults,
        forKey key: String
    ) -> PersistedJsonLoad<Value> {
        guard let raw = defaults.object(forKey: key) else { return .missing }
        guard let data = raw as? Data, let decoded = try? JSONDecoder().decode(type, from: data) else {
            return .corrupt
        }
        return .loaded(decoded)
    }

    package static func loadString<Value: Decodable>(
        _ type: Value.Type,
        from defaults: UserDefaults,
        forKey key: String
    ) -> PersistedJsonLoad<Value> {
        guard let raw = defaults.object(forKey: key) else { return .missing }
        guard let text = raw as? String, let decoded = try? JSONDecoder().decode(type, from: Data(text.utf8)) else {
            return .corrupt
        }
        return .loaded(decoded)
    }

    package static func loadDictionary(
        from defaults: UserDefaults,
        forKey key: String
    ) -> PersistedJsonLoad<[String: String]> {
        guard let raw = defaults.object(forKey: key) else { return .missing }
        guard let dict = raw as? [String: String] else { return .corrupt }
        return .loaded(dict)
    }

    package static func loadStringArray(
        from defaults: UserDefaults,
        forKey key: String
    ) -> PersistedJsonLoad<[String]> {
        guard let raw = defaults.object(forKey: key) else { return .missing }
        guard let array = raw as? [String] else { return .corrupt }
        return .loaded(array)
    }

    package static func loadFile<Value: Decodable>(
        _ type: Value.Type,
        from url: URL
    ) -> PersistedJsonLoad<Value> {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(type, from: data) else
        {
            return .corrupt
        }
        return .loaded(decoded)
    }
}
