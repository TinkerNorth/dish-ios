// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// D-103 / D-104 pre-launch game details & sparse Per-Game stream settings sheet:
/// 16:9 hero banner with scrim legibility, filled `Play` CTA, optional `Close app`,
/// offline metadata rows, and 10-knob sparse Per-Game overrides (`Default` vs
/// `Custom` + `Reset to default`).
struct GameDetailSheet: View {
    let pcId: String
    let appId: String

    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(PlaySessionStore.self) private var playStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        let state = gameDetailSheetState(
            pcId: pcId,
            appId: appId,
            paired: connectionsStore.pairedConnectionsWithoutLatency,
            apps: libraryStore.libraryApps(for: pcId),
            resolvedSettings: settingsStore.resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false),
            sparseOverrides: settingsStore.perGameSparseSettings(for: pcId, appId: appId),
            inheritedSettings: settingsStore.inheritedStreamSettings(for: pcId, appId: appId),
            displayMetrics: settingsStore.displayMetrics,
            capabilities: settingsStore.streamCapabilityGate(for: pcId),
            screenPcs: playStore.homePlayCardsFacts.pcs,
            now: connectionsStore.clockNow
        )
        GameDetailSheetBody(
            state: state,
            fetchArt: makeArtworkFetcher(),
            play: playGame,
            closeApp: closeGame,
            updateSettings: updatePerGameSettings,
            resetSettings: resetPerGameSettings,
            dismiss: dismissSheet
        )
        .presentationSizing(.form)
    }

    private func playGame() {
        navigation.send(.closeSheet)
        if case let .openJoinChoice(joinPcId, joinAppId) = playStore.requestPlay(appId: appId, on: pcId) {
            navigation.send(.openSheet(.multiStreamJoin(pcId: joinPcId, appId: joinAppId)))
        }
    }

    private func closeGame() {
        playStore.performScreen(.closeApp(appId), on: pcId)
    }

    private func updatePerGameSettings(_ mutate: (inout StreamQuickSettings) -> Void) {
        let base = settingsStore.inheritedStreamSettings(for: pcId, appId: appId)
        var next = settingsStore.resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false)
        mutate(&next)
        let diff = SparseStreamSettings.diff(from: base, to: next)
        settingsStore.updatePerGameSparseSettings(for: pcId, appId: appId) { $0 = diff }
    }

    private func resetPerGameSettings() {
        settingsStore.resetPerGameSettings(for: pcId, appId: appId)
    }

    private func dismissSheet() {
        navigation.send(.closeSheet)
    }

    private func makeArtworkFetcher() -> DishArtworkFetcher {
        let store = libraryStore
        return { request, etag in
            await store.fetchAppArtworkBytes(
                pcId: request.pcId,
                appId: request.appId,
                kind: request.kind,
                ifNoneMatch: etag
            )
        }
    }
}

struct GameDetailSheetBody: View {
    let state: GameDetailSheetState
    var fetchArt: DishArtworkFetcher = noOpArtworkFetcher
    let play: @MainActor () -> Void
    let closeApp: @MainActor () -> Void
    let updateSettings: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    let resetSettings: @MainActor () -> Void
    let dismiss: @MainActor () -> Void

    @State private var closingApp: CloseAppConfirmState?

    var body: some View {
        NavigationStack {
            List {
                heroSection
                actionsSection
                if state.hasMetadata {
                    metadataSection
                }
                StreamSettingsKnobSections(state: state.quickSettings, update: updateSettings)
                if state.quickSettings.canReset {
                    resetSection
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
        .modifier(CloseAppDialog(state: $closingApp) { _ in closeApp() })
    }

    private var heroSection: some View {
        Section {
            ZStack(alignment: .bottomLeading) {
                DishArtworkView(request: state.heroRequest, contentMode: .fill, fetch: fetchArt) {
                    DishArtworkFallbackTile(
                        appId: state.appId,
                        title: state.title,
                        symbol: state.symbol,
                        isBigPicture: state.isBigPicture,
                        sourceBadge: state.sourceBadge
                    )
                }
                LinearGradient(
                    colors: [.clear, DishTheme.artScrim],
                    startPoint: .top,
                    endPoint: .bottom
                )
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(state.title)
                        .font(DishFont.title)
                        .foregroundStyle(DishTheme.artOnScrim)
                        .lineLimit(2)
                    Text(state.subtitle)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.artOnScrim)
                        .lineLimit(1)
                }
                .padding(DishSpace.s6)
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous))
            .listRowInsets(EdgeInsets())
        }
        .listRowBackground(EmptyView())
    }

    private var actionsSection: some View {
        Section {
            Button(action: play) {
                Label(state.playTitle, systemImage: DishSymbol.resume)
            }
            .buttonStyle(DishCardActionStyle(emphasis: .prominent))
            .listRowInsets(EdgeInsets())
            if let closeTitle = state.closeTitle {
                Button(action: askCloseApp) {
                    Label(closeTitle, systemImage: DishSymbol.closeApp)
                }
                .buttonStyle(DishCardActionStyle(emphasis: .tonal))
                .listRowInsets(EdgeInsets())
            }
        } footer: {
            SettingsFooter(text: state.settingsFooter)
        }
        .listRowBackground(EmptyView())
    }

    private var metadataSection: some View {
        Section {
            ForEach(state.metadataRows) { row in
                LabeledContent(row.label, value: row.value)
                    .foregroundStyle(DishTheme.onSurface)
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private var resetSection: some View {
        Section {
            RowButton(action: resetSettings) {
                Text(state.quickSettings.resetTitle)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.primary)
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private func askCloseApp() {
        closingApp = state.closeConfirm
    }
}
