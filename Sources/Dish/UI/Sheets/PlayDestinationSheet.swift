// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Destination picker sheet for choosing where a PC's picture plays (`This iPhone`,
/// deduplicated `Dish on TV (Recommended)`, or `Chromecast (No app needed)`).
struct PlayDestinationSheet: View {
    let pcId: String
    var onDismiss: (@MainActor () -> Void)?

    @Environment(PlaySessionStore.self) private var playStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        let state = playDestinationSheetState(pcs: playStore.homePlayCardsFacts.pcs, pcId: pcId)
        PlayDestinationSheetBody(
            state: state,
            selectTarget: selectTarget,
            pullHere: pullHere,
            stopTv: stopTv,
            dismiss: dismissSheet
        )
        .onAppear { playStore.performScreen(.startTargetsPolling, on: pcId) }
        .onDisappear { playStore.performScreen(.stopTargetsPolling, on: pcId) }
    }

    private func selectTarget(_ target: String) {
        playStore.performScreen(.setVideoTarget(target), on: pcId)
        dismissSheet()
    }

    private func pullHere() {
        playStore.showScreenHere(on: pcId)
        dismissSheet()
    }

    private func stopTv() {
        playStore.performScreen(.stopStreaming, on: pcId)
        dismissSheet()
    }

    private func dismissSheet() {
        if let onDismiss {
            onDismiss()
        } else {
            navigation.send(.closeSheet)
        }
    }
}

struct PlayDestinationSheetBody: View {
    let state: PlayDestinationSheetState
    let selectTarget: @MainActor (String) -> Void
    let pullHere: @MainActor () -> Void
    let stopTv: @MainActor () -> Void
    let dismiss: @MainActor () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    optionRow(state.thisDeviceOption)
                }
                .listRowBackground(DishTheme.surface)

                if !state.dishTvOptions.isEmpty {
                    Section {
                        ForEach(state.dishTvOptions) { option in
                            optionRow(option)
                            if let advTarget = option.advancedWebCastTarget,
                               let advTitle = option.advancedWebCastTitle
                            {
                                DisclosureGroup(advTitle) {
                                    RowButton { selectTarget(advTarget) } label: {
                                        Text(option.title)
                                            .font(DishFont.body)
                                            .foregroundStyle(DishTheme.primary)
                                    }
                                }
                                .font(DishFont.detail)
                                .foregroundStyle(DishTheme.muted)
                            }
                        }
                    } header: {
                        SectionEyebrow(title: state.dishTvSectionTitle, color: DishTheme.muted)
                    }
                    .listRowBackground(DishTheme.surface)
                }

                chromecastSection

                if state.pullHereTitle != nil {
                    Section {
                        if let pullTitle = state.pullHereTitle {
                            RowButton(action: pullHere) {
                                Label(pullTitle, systemImage: DishSymbol.picture)
                                    .font(DishFont.headline)
                                    .foregroundStyle(DishTheme.primary)
                            }
                        }
                        if let stopTitle = state.stopTvTitle {
                            RowButton(action: stopTv) {
                                Label(stopTitle, systemImage: DishSymbol.stop)
                                    .font(DishFont.body)
                                    .foregroundStyle(DishTheme.error)
                            }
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
                ToolbarItem(placement: .confirmationAction) {
                    Button(state.doneTitle, action: dismiss)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var chromecastSection: some View {
        Section {
            if let warning = state.firewallWarning {
                ErrorBanner(tone: .warning, title: warning, detail: nil)
                    .listRowInsets(EdgeInsets())
            }
            ForEach(state.chromecastOptions) { option in
                optionRow(option)
            }
            if let footer = state.emptyFooter {
                HStack(spacing: DishSpace.s3) {
                    if state.searching {
                        ProgressView().controlSize(.small)
                    }
                    Text(footer)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
        } header: {
            SectionEyebrow(title: state.chromecastSectionTitle, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }

    private func optionRow(_ option: PlayDestinationOption) -> some View {
        RowButton { selectTarget(option.target) } label: {
            HStack(spacing: DishSpace.s4) {
                Image(systemName: option.symbol)
                    .font(DishFont.headline)
                    .foregroundStyle(DishTheme.primary)
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(option.title)
                        .font(DishFont.body)
                        .foregroundStyle(DishTheme.onSurface)
                    if let subtitle = option.subtitle {
                        Text(subtitle)
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.muted)
                    }
                }
                Spacer()
                if option.selected {
                    Image(systemName: DishSymbol.check)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.primary)
                }
            }
        }
    }
}
