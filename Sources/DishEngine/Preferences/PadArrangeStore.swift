// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Persists `PadArrange` per-skin layouts independently for landscape and
/// upright orientations plus the player's chosen on-screen `PadSkin` (D-73).
@MainActor
@Observable
package final class PadArrangeStore {
    private static let layoutsKey = "pad_arrange_layouts_v1"
    private static let skinKey = "pad_skin_override_v1"

    package private(set) var layouts: [String: PadSkinArrangement]
    package private(set) var skinOverride: PadSkin?
    @ObservationIgnored private let defaults: UserDefaults?

    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.layoutsKey),
           let decoded = try? JSONDecoder().decode([String: PadSkinArrangement].self, from: data)
        {
            layouts = Self.migrateLegacyKeys(decoded)
        } else {
            layouts = [:]
        }
        skinOverride = defaults?.string(forKey: Self.skinKey).flatMap(PadSkin.init(rawValue:))
    }

    package func arrangement(skin: PadSkin, orientation: PadArrangeOrientation) -> PadSkinArrangement {
        layouts[Self.slotKey(skin: skin, orientation: orientation)] ?? .default
    }

    package func update(
        skin: PadSkin,
        orientation: PadArrangeOrientation,
        cluster: PadCluster,
        _ transform: (inout PadClusterLayout) -> Void
    ) {
        let key = Self.slotKey(skin: skin, orientation: orientation)
        let current = layouts[key] ?? .default
        let updated = current.updating(cluster, transform)
        guard updated != current else { return }
        layouts[key] = updated
        persistLayouts()
    }

    package func reset(skin: PadSkin, orientation: PadArrangeOrientation) {
        let key = Self.slotKey(skin: skin, orientation: orientation)
        guard layouts.removeValue(forKey: key) != nil else { return }
        persistLayouts()
    }

    package func setSkin(_ skin: PadSkin?) {
        skinOverride = skin
        if let skin {
            defaults?.set(skin.rawValue, forKey: Self.skinKey)
        } else {
            defaults?.removeObject(forKey: Self.skinKey)
        }
    }

    private func persistLayouts() {
        if let data = try? JSONEncoder().encode(layouts) {
            defaults?.set(data, forKey: Self.layoutsKey)
        }
    }

    private static func slotKey(skin: PadSkin, orientation: PadArrangeOrientation) -> String {
        "\(skin.rawValue):\(orientation.rawValue)"
    }

    /// Migrates pre-orientation flat skin keys (e.g. `"xbox"`) into explicit
    /// `":landscape"` slots without overwriting newer orientation-keyed entries.
    private static func migrateLegacyKeys(_ decoded: [String: PadSkinArrangement]) -> [String: PadSkinArrangement] {
        var result: [String: PadSkinArrangement] = [:]
        for (key, value) in decoded where key.contains(":") {
            result[key] = value
        }
        for (key, value) in decoded where !key.contains(":") {
            let landscapeKey = "\(key):\(PadArrangeOrientation.landscape.rawValue)"
            if result[landscapeKey] == nil {
                result[landscapeKey] = value
            }
        }
        return result
    }
}
