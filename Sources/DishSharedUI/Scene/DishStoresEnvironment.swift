// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Shared environment injector (`ERR-R4-13`) living in `DishSharedUI` so both
/// `Dish` (`DishScene`) and `DishTV` (`DishTVScene`) attach all 6 narrow
/// `@Observable` Layer-4 UI stores without exposing `AppContainer` to Views.
package extension View {
    func dishStores(_ container: AppContainer) -> some View {
        environment(container.playStore)
            .environment(container.connectionsStore)
            .environment(container.controllersStore)
            .environment(container.libraryStore)
            .environment(container.settingsStore)
            .environment(container.diagnosticsStore)
    }
}
