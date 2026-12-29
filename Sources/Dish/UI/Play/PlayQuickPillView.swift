// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// Subtle top-trailing floating quick pill over live video (`D-108`) allowing
/// 1-tap access to the Command Overlay and Soft Keyboard while fading to
/// `DishOpacity.touchPillIdle` (`0.24`) at rest.
struct PlayQuickPillView: View {
    let menuLabel: String
    let keyboardLabel: String
    let onSummonOverlay: @MainActor () -> Void
    let onToggleKeyboard: @MainActor () -> Void

    var body: some View {
        HStack(spacing: DishSpace.s2) {
            Button(action: onToggleKeyboard) {
                Image(systemName: DishSymbol.keyboard)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.playPillText)
                    .frame(width: DishSize.quickPillHeight, height: DishSize.quickPillHeight)
            }
            .buttonStyle(.round)
            .accessibilityLabel(Text(keyboardLabel))
            Button(action: onSummonOverlay) {
                Image(systemName: DishSymbol.controls)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.playPillText)
                    .frame(width: DishSize.quickPillHeight, height: DishSize.quickPillHeight)
            }
            .buttonStyle(.round)
            .accessibilityLabel(Text(menuLabel))
        }
        .padding(.horizontal, DishSpace.s2)
        .frame(height: DishSize.quickPillHeight)
        .background(Capsule().fill(DishTheme.playPillSurface))
        .overlay(Capsule().strokeBorder(DishTheme.playPillBorder, lineWidth: DishSize.contrastStroke))
        .opacity(DishOpacity.touchPillIdle)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.quickPill")
    }
}
