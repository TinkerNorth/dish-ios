// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The stream settings' three stored tiers, kept in one `UserDefaults`:
/// the global defaults, each PC's overrides and each game's.
@MainActor
package struct StreamSettingsStores {
    package let global: GlobalStreamSettingsStore
    package let perPc: StreamQuickSettingsStore
    package let perGame: PerGameStreamSettingsStore

    package init(defaults: UserDefaults) {
        global = GlobalStreamSettingsStore(defaults: defaults)
        perPc = StreamQuickSettingsStore(defaults: defaults)
        perGame = PerGameStreamSettingsStore(defaults: defaults)
    }
}
