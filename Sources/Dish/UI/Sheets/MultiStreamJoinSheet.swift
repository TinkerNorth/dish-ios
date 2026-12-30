// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Protocol 8 join choice sheet presented when another viewer is actively
/// streaming from a v8 Satellite PC (`D-106`, `D-112`, `MS-IOS-07`).
struct MultiStreamJoinSheet: View {
    let pcId: String
    let appId: String?

    @Environment(PlaySessionStore.self) private var playStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        let state = multiStreamJoinSheetState(
            pcs: playStore.homePlayCardsFacts.pcs,
            pcId: pcId,
            facts: playStore.multiStreamFacts(for: pcId)
        )
        MultiStreamJoinSheetBody(
            state: state,
            choose: chooseMode,
            cancel: closeSheet
        )
        .onAppear(perform: refreshDisplays)
        .onDisappear(perform: clearConflict)
    }

    private func closeSheet() {
        playStore.performMultiStream(.clearMultiStreamConflict, on: pcId)
        navigation.send(.closeSheet)
    }

    private func clearConflict() {
        playStore.performMultiStream(.clearMultiStreamConflict, on: pcId)
    }

    private func refreshDisplays() {
        playStore.performMultiStream(.refreshHostDisplays, on: pcId)
        playStore.performMultiStream(.refreshStreamsRoster, on: pcId)
    }

    private func chooseMode(_ mode: MultiStreamJoinMode) {
        navigation.send(.closeSheet)
        playStore.performMultiStream(.joinMultiStream(mode: mode, appId: appId), on: pcId)
    }
}

struct MultiStreamJoinSheetBody: View {
    let state: MultiStreamJoinSheetState
    let choose: @MainActor (MultiStreamJoinMode) -> Void
    let cancel: @MainActor () -> Void

    @State private var confirmTakeOver = false

    var body: some View {
        NavigationStack {
            List {
                if let conflictMessage = state.conflictMessage {
                    conflictSection(message: conflictMessage, fallbackDisplayId: state.conflictFallbackDisplayId)
                }
                joinSection
                if !state.unusedPhysicalDisplays.isEmpty {
                    unusedMonitorsSection
                }
                virtualDisplaySection
                if let takeOverTitle = state.takeOverTitle,
                   let takeOverSubtitle = state.takeOverSubtitle
                {
                    takeOverSection(title: takeOverTitle, subtitle: takeOverSubtitle)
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
            .confirmationDialog(
                state.confirmTakeOverTitle,
                isPresented: $confirmTakeOver,
                titleVisibility: .visible
            ) {
                Button(state.confirmTakeOverAction, role: .destructive) {
                    choose(.takeOver)
                }
                Button(state.cancelTitle, role: .cancel) {}
            } message: {
                Text(state.confirmTakeOverMessage)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func conflictSection(message: String, fallbackDisplayId: String?) -> some View {
        Section {
            ErrorBanner(tone: .warning, title: message, detail: nil)
                .listRowInsets(EdgeInsets())
            if let fallbackDisplayId {
                Button(state.joinLiveScreenTitle) {
                    choose(.watchTogether(displayId: fallbackDisplayId))
                }
                .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                .accessibilityIdentifier("multiStreamJoin.fallbackJoin")
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private var joinSection: some View {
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
        }
        .listRowBackground(DishTheme.surface)
    }

    private var unusedMonitorsSection: some View {
        Section {
            ForEach(state.unusedPhysicalDisplays) { display in
                choiceRow(
                    title: display.title,
                    subtitle: display.subtitle,
                    symbol: DishSymbol.picture,
                    iconColor: DishTheme.primary,
                    titleColor: DishTheme.onSurface,
                    enabled: true
                ) {
                    choose(.unusedPhysicalDisplay(displayId: display.id))
                }
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private var virtualDisplaySection: some View {
        Section {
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
        } footer: {
            Text(state.sharedFocusNote)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }

    private func takeOverSection(title: String, subtitle: String) -> some View {
        Section {
            choiceRow(
                title: title,
                subtitle: subtitle,
                symbol: DishSymbol.moveScreen,
                iconColor: DishTheme.error,
                titleColor: DishTheme.error,
                enabled: true
            ) {
                confirmTakeOver = true
            }
        }
        .listRowBackground(DishTheme.surface)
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
