// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Gates `.refreshable` so pulling down never bypasses the Local Network
/// primer (`D-67`, `D-83.1`) or fires while Local Network permission is denied.
struct RefreshableWhenPrimed: ViewModifier {
    let enabled: Bool
    let action: @MainActor () async -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.refreshable { await action() }
        } else {
            content
        }
    }
}
