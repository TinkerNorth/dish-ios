// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Anchor identifier for `N-5` active-tab re-tap scroll-to-top.
enum ScrollTopAnchor: Hashable {
    case top
}

/// Zero-height top anchor for `ScrollViewReader` scroll-to-top (`N-5`).
struct ScrollTopAnchorView: View {
    var body: some View {
        Color.clear
            .frame(height: 0)
            .accessibilityHidden(true)
            .id(ScrollTopAnchor.top)
    }
}
