// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTV
import SwiftUI

/// Native Apple TV (`tvOS 26+`) entry point. All shared core, engine, tokens,
/// media, and 10-foot UI live in the `Dish` Swift package beside this target.
@main
struct DishTVApp: App {
    var body: some Scene {
        DishTVScene()
    }
}
