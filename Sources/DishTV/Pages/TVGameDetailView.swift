// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// 10-foot Apple TV pre-launch Game Detail & sparse Per-Game Stream Settings
/// screen (`TVRoute.gameDetail(pcId, appId)`, `D-103`, `D-104`).
package struct TVGameDetailView: View {
    let pcId: String
    let appId: String

    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(PlaySessionStore.self) private var playStore
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(TVShellState.self) private var shell
    @State private var confirmCloseApp = false

    private let words = L10n.app
    private let metadataColumns = Array(repeating: GridItem(.flexible(), spacing: DishSpace.s6, alignment: .leading), count: 3)

    package var body: some View {
        let state = tvGameDetailPageState(
            pcId: pcId,
            appId: appId,
            paired: connectionsStore.pairedConnectionsWithoutLatency,
            homeCards: playStore.homePlayCardsFacts,
            apps: libraryStore.libraryApps(for: pcId),
            now: connectionsStore.clockNow,
            words: words
        )
        let resolved = settingsStore.resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false)
        let sparse = settingsStore.perGameSparseSettings(for: pcId, appId: appId)
        let inherited = settingsStore.inheritedStreamSettings(for: pcId, appId: appId)

        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s12) {
                heroBanner(state: state)
                actionButtons(playTitle: state.playTitle, isRunning: state.isRunning)
                metadataSection(items: state.metadata)
                VStack(alignment: .leading, spacing: DishSpace.s5) {
                    TVSectionHeader(title: words.gameSettingsTitle, detail: words.appliesOnNextLaunch)
                    TVStreamSettingsGrid(
                        current: resolved,
                        display: settingsStore.displayMetrics,
                        capabilities: settingsStore.streamCapabilityGate(for: pcId),
                        sparseOverrides: sparse,
                        inherited: inherited,
                        isMoonlight: state.isMoonlight,
                        onUpdate: updatePerGameSettings,
                        onReset: { settingsStore.resetPerGameSettings(for: pcId, appId: appId) }
                    )
                }
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .navigationTitle(state.title)
        .confirmationDialog(state.closeConfirmTitle, isPresented: $confirmCloseApp, titleVisibility: .visible) {
            Button(words.closeAppAction, role: .destructive) {
                playStore.performScreen(.closeApp(appId), on: pcId)
            }
            Button(words.cancel, role: .cancel) {}
        } message: {
            Text(state.closeConfirmMessage)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.gameDetail.\(appId)")
    }

    private func heroBanner(state: TVGameDetailPageState) -> some View {
        ZStack(alignment: .bottomLeading) {
            DishArtworkView(request: state.heroRequest, contentMode: .fill, fetch: makeArtworkFetcher()) {
                DishArtworkFallbackTile(
                    appId: appId,
                    title: state.title,
                    symbol: state.symbol,
                    isBigPicture: state.isBigPicture,
                    sourceBadge: state.sourceBadge
                )
            }
            LinearGradient(colors: [.clear, DishTheme.artScrim], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Text(state.title)
                    .font(DishFont.title)
                    .foregroundStyle(DishTheme.artOnScrim)
                Text(state.pcName)
                    .font(DishFont.subheadline)
                    .foregroundStyle(DishTheme.artOnScrim)
            }
            .padding(DishSpace.s8)
        }
        .frame(maxWidth: .infinity)
        .frame(height: TVMetrics.drawerWidth)
        .clipShape(RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.contrastStroke)
        )
    }

    private func actionButtons(playTitle: String, isRunning: Bool) -> some View {
        HStack(spacing: DishSpace.s5) {
            Button {
                if case let .openJoinChoice(joinPcId, joinAppId) = playStore.requestPlay(appId: appId, on: pcId) {
                    shell.openMultiStreamJoin(pcId: joinPcId, appId: joinAppId)
                }
            } label: {
                Label(playTitle, systemImage: DishSymbol.resume)
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .filled))
            .accessibilityIdentifier("tv.gameDetail.play")

            if isRunning {
                Button { confirmCloseApp = true } label: {
                    Label(words.closeAppAction, systemImage: DishSymbol.closeApp)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .destructive))
                .accessibilityIdentifier("tv.gameDetail.close")
            }
        }
        .focusSection()
    }

    @ViewBuilder
    private func metadataSection(items: [TVGameDetailPageState.MetadataItem]) -> some View {
        if !items.isEmpty {
            LazyVGrid(columns: metadataColumns, spacing: DishSpace.s6) {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        Text(item.label)
                            .font(DishFont.caption)
                            .foregroundStyle(DishTheme.muted)
                        Text(item.value)
                            .font(DishFont.subheadline)
                            .foregroundStyle(DishTheme.onSurface)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(DishSpace.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                    .fill(DishTheme.surface)
            )
        }
    }

    private func updatePerGameSettings(_ mutate: (inout StreamQuickSettings) -> Void) {
        let base = settingsStore.inheritedStreamSettings(for: pcId, appId: appId)
        var next = settingsStore.resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false)
        mutate(&next)
        let diff = SparseStreamSettings.diff(from: base, to: next)
        settingsStore.updatePerGameSparseSettings(for: pcId, appId: appId) { $0 = diff }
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
