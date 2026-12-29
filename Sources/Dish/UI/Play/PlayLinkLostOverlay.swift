// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

struct PlayLinkLostOverlay: View {
    let state: PlayLinkLostState
    let reconnect: @MainActor () -> Void
    let leave: @MainActor () -> Void

    var body: some View {
        ZStack {
            DishTheme.scrim.ignoresSafeArea()
            VStack(spacing: DishSpace.s6) {
                RowGlyph(symbol: DishSymbol.warning, tint: DishTheme.error, fill: DishTheme.errorDim)
                Text(state.title)
                    .font(DishFont.title)
                    .foregroundStyle(DishTheme.onSurface)
                Text(state.body)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.muted)
                    .multilineTextAlignment(.center)
                HStack(spacing: DishSpace.s6) {
                    Button(state.leaveTitle, action: leave)
                        .buttonStyle(DishCardActionStyle(emphasis: .tonal))
                    Button(state.reconnectTitle, action: reconnect)
                        .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                }
            }
            .padding(DishSpace.s12)
            .frame(maxWidth: DishSize.iPadHomeColumn)
            .background(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous).fill(DishTheme.surface))
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                    .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.contrastStroke)
            )
            .padding(DishSpace.page)
        }
    }
}
