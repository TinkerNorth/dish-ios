// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Protocol 8 join choice sheet presented when another viewer is actively
/// streaming from a v8 Satellite PC ("Watch or play together" vs "My own virtual screen").
struct MultiStreamJoinSheet: View {
    let pcId: String
    let appId: String?

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        let state = multiStreamJoinSheetState(
            pcs: model.screenPlayFacts.pcs,
            pcId: pcId,
            facts: model.multiStreamFacts(for: pcId)
        )
        MultiStreamJoinSheetBody(
            state: state,
            choose: chooseMode,
            cancel: { navigation.send(.closeSheet) }
        )
    }

    private func chooseMode(_ mode: MultiStreamJoinMode) {
        navigation.send(.closeSheet)
        model.joinMultiStream(mode: mode, appId: appId, on: pcId)
    }
}

struct MultiStreamJoinSheetBody: View {
    let state: MultiStreamJoinSheetState
    let choose: @MainActor (MultiStreamJoinMode) -> Void
    let cancel: @MainActor () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    choiceRow(
                        title: state.watchTogetherTitle,
                        subtitle: state.watchTogetherSubtitle,
                        symbol: DishSymbol.viewers,
                        iconColor: DishTheme.primary,
                        titleColor: DishTheme.onSurface,
                        enabled: true
                    ) {
                        choose(.watchTogether(displayId: state.watchTogetherDisplayId))
                    }
                    choiceRow(
                        title: state.ownVirtualTitle,
                        subtitle: state.ownVirtualSubtitle,
                        symbol: DishSymbol.picture,
                        iconColor: state.ownVirtualIconColor,
                        titleColor: state.ownVirtualTitleColor,
                        enabled: state.ownVirtualEnabled
                    ) {
                        choose(.ownVirtualScreen)
                    }
                    if let limit = state.ownVirtualLimitNote {
                        Text(limit)
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.warning)
                    }
                }
                .listRowBackground(DishTheme.surface)

                if let takeOverTitle = state.takeOverTitle,
                   let takeOverSubtitle = state.takeOverSubtitle
                {
                    Section {
                        choiceRow(
                            title: takeOverTitle,
                            subtitle: takeOverSubtitle,
                            symbol: DishSymbol.moveScreen,
                            iconColor: DishTheme.primary,
                            titleColor: DishTheme.onSurface,
                            enabled: true
                        ) {
                            choose(.takeOver)
                        }
                    }
                    .listRowBackground(DishTheme.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DishTheme.background)
            .navigationTitle(state.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(state.cancelTitle, action: cancel)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func choiceRow(
        title: String,
        subtitle: String,
        symbol: String,
        iconColor: Color,
        titleColor: Color,
        enabled: Bool,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        RowButton(action: action) {
            HStack(spacing: DishSpace.s5) {
                Image(systemName: symbol)
                    .font(DishFont.headline)
                    .foregroundStyle(iconColor)
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(title)
                        .font(DishFont.headline)
                        .foregroundStyle(titleColor)
                    Text(subtitle)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
                Spacer(minLength: DishSpace.s2)
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
        .disabled(!enabled)
    }
}
