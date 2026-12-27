// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// 10-foot Apple TV layout, focus, and typography metrics backed directly by
/// generated `DishTokens` (`D-97`), keeping `DishTV` views free of raw numbers
/// and avoiding `DishFont`/`DishSpace` symbol collisions between `DishTokens`
/// and `DishSharedUI`.
package enum TVMetrics {
    package static let safeX: CGFloat = DishLayout.tvSafeXApple
    package static let safeY: CGFloat = DishLayout.tvSafeYApple
    package static let drawerWidth: CGFloat = DishLayout.tvDrawerWidth
    package static let posterCardMinWidth: CGFloat = DishLayout.posterCardMinWidth
    package static let focusRing: CGFloat = DishSize.tvFocusRing
    package static let focusScale: CGFloat = DishMotion.tvFocusScale
    package static let pressScale: CGFloat = DishMotion.pressScale
    package static let target: CGFloat = DishSize.target
    package static let glyphXl: CGFloat = DishSize.glyphXl
    package static let cardRadius: CGFloat = DishRadius.card
    package static let tileRadius: CGFloat = DishRadius.tile
    package static let floatingRadius: CGFloat = DishRadius.floating
    package static let barRadius: CGFloat = DishRadius.bar
    package static let space16: CGFloat = DishSpace.s16
    package static let space24: CGFloat = DishSpace.s24
    #if os(tvOS)
    package static let hudMono: Font = DishFont.hudMono
    #else
    package static let hudMono: Font = DishFont.monoDetail.monospacedDigit()
    #endif
}
