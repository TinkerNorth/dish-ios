// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// 380 pt right-side Apple TV drawer for moving an active Satellite screen
/// between Apple TV and discovered Chromecast targets (`D-107`).
struct TVPlayDestinationDrawer: View {
    let pcId: String
    let fact: PcScreenFact?
    let onSelectTarget: @MainActor (String) -> Void
    let onClose: @MainActor () -> Void

    private let words = L10n.app

    var body: some View {
        let placement = fact?.state?.video.placement ?? .none
        let targets = fact?.targets.targets ?? []
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            Text(words.moveScreenAction)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    destinationButton(
                        title: words.thisPhone,
                        selected: placement == .selfDevice
                    ) {
                        onSelectTarget("self")
                        onClose()
                    }
                    if fact?.targets.castBlocked == true {
                        Text(words.castFirewallBlockedHint)
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.warning)
                    }
                    ForEach(targets) { target in
                        let isSelected: Bool = if case let .cast(id, _, _) = placement {
                            id == target.id
                        } else {
                            false
                        }
                        destinationButton(
                            title: target.nativeDish?.name ?? target.name,
                            selected: isSelected
                        ) {
                            onSelectTarget(target.id)
                            onClose()
                        }
                    }
                    if targets.isEmpty {
                        Text(fact?.targets.searching == true ? words.lookingForTVs : words.noTVsFound)
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.muted)
                    }
                }
                .padding(.vertical, DishSpace.s2)
            }
            Button(words.done, action: onClose)
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .accessibilityIdentifier("tv.destination.done")
        }
        .padding(DishSpace.s8)
        .frame(width: TVMetrics.drawerWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
        )
        .focusSection()
        #if os(tvOS)
        .onExitCommand(perform: onClose)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.destinationDrawer")
    }

    private func destinationButton(
        title: String,
        selected: Bool,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: DishSpace.s3) {
                Text(title)
                    .font(DishFont.subheadline)
                    .foregroundStyle(DishTheme.onSurface)
                Spacer(minLength: DishSpace.s2)
                if selected {
                    Image(systemName: DishSymbol.check)
                        .foregroundStyle(DishTheme.primary)
                }
            }
        }
        .buttonStyle(TVRowButtonStyle())
    }
}
