// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// 10-foot Apple TV rich offline game library (`D-104`):
/// - `@FocusState`-driven full-width `16:9` hero backdrop crossfade behind `artScrim`
/// - Filter chips (`All`, `Installed`, `Running`, sources, `Custom settings`),
///   sort cycling, and `Refresh library`
/// - Pinned `16:9` widescreen launcher row (`Desktop`, `Steam Big Picture`, `Playnite`)
/// - `2:3` parallax focus poster grid (`TVMetrics.focusScale`, `TVMetrics.focusRing`),
///   tap opening `TVGameDetailView`, hold-Select `.contextMenu` (`Play`, `Details and settings`, `Close app`).
package struct TVAllAppsView: View {
    let pcId: String

    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(PlaySessionStore.self) private var playStore
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(TVShellState.self) private var shell

    @FocusState private var focusedAppId: String?
    @State private var searchQuery = ""
    @State private var selectedFilter: LibraryFilterKind = .all
    @State private var selectedSort: LibrarySortOrder = .recommended
    @State private var closingApp: (id: String, name: String)?

    private let words = L10n.app
    private let launcherColumns = Array(repeating: GridItem(.flexible(), spacing: DishSpace.s6), count: 4)
    private let posterColumns = [GridItem(.adaptive(minimum: TVMetrics.posterCardMinWidth), spacing: DishSpace.s6)]

    package var body: some View {
        let state = tvAllAppsPageState(
            pcId: pcId,
            paired: connectionsStore.pairedConnectionsWithoutLatency,
            homeCards: playStore.homePlayCardsFacts,
            rawApps: libraryStore.libraryApps(for: pcId),
            customIds: libraryStore.customSettingsAppIds(for: pcId),
            scanning: libraryStore.isScanningLibrary(for: pcId),
            query: TVLibraryQuery(
                searchQuery: searchQuery,
                filter: selectedFilter,
                sort: selectedSort,
                focusedAppId: focusedAppId
            ),
            words: words
        )
        let fetchArt = makeArtworkFetcher()

        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s8) {
                if let focusedTile = state.focusedTile {
                    heroBackdrop(for: focusedTile, meta: state.heroMeta, fetchArt: fetchArt)
                }
                controlsRow(state: state)
                if state.scanning {
                    Text(words.scanningLibraryStatus)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
                if !state.launchers.isEmpty {
                    LazyVGrid(columns: launcherColumns, spacing: DishSpace.s6) {
                        ForEach(state.launchers) { tile in
                            libraryCard(tile: tile, screen: state.screen, aspectRatio: 16.0 / 9.0, fetchArt: fetchArt)
                        }
                    }
                    .focusSection()
                }
                if !state.posters.isEmpty {
                    LazyVGrid(columns: posterColumns, spacing: DishSpace.s6) {
                        ForEach(state.posters) { tile in
                            libraryCard(tile: tile, screen: state.screen, aspectRatio: 2.0 / 3.0, fetchArt: fetchArt)
                        }
                    }
                    .focusSection()
                }
                if state.isEmpty {
                    let clearAction: (@MainActor () -> Void)? = state.clearFilterTitle == nil ? nil : clearFilter
                    TVEmptyStateCard(
                        symbol: DishSymbol.library,
                        title: words.noMatchingApps,
                        bodyText: state.pcName,
                        actionTitle: state.clearFilterTitle,
                        action: clearAction
                    )
                }
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .searchable(text: $searchQuery, prompt: Text(words.searchLibraryPrompt))
        .navigationTitle(state.pcName)
        .onAppear { libraryStore.refreshGameLibrary(for: pcId, force: false) }
        .confirmationDialog(
            words.closeAppConfirmTitle(tvCloseAppFallbackTitle(closingApp?.name, words: words)),
            isPresented: closingDialogBinding,
            titleVisibility: .visible
        ) {
            if let app = closingApp {
                Button(words.closeAppAction, role: .destructive) {
                    playStore.performScreen(.closeApp(app.id), on: pcId)
                    closingApp = nil
                }
            }
            Button(words.cancel, role: .cancel) { closingApp = nil }
        } message: {
            Text(tvCloseAppConfirmMessage(
                appName: tvCloseAppFallbackTitle(closingApp?.name, words: words),
                screen: state.screen,
                words: words
            ))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.allApps")
    }

    private var closingDialogBinding: Binding<Bool> {
        Binding(
            get: { closingApp != nil },
            set: { presented in
                if !presented {
                    closingApp = nil
                }
            }
        )
    }

    private func heroBackdrop(
        for tile: TVPlayTileItem,
        meta: String,
        fetchArt: @escaping DishArtworkFetcher
    ) -> some View {
        ZStack(alignment: .bottomLeading) {
            DishArtworkView(request: tile.heroRequest, contentMode: .fill, fetch: fetchArt) {
                DishTheme.surfaceDim
            }
            .id(tile.id)
            .transition(.opacity)
            LinearGradient(colors: [.clear, DishTheme.artScrim], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Text(tile.title)
                    .font(DishFont.title)
                    .foregroundStyle(DishTheme.artOnScrim)
                    .lineLimit(1)
                Text(meta)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.artOnScrim)
                    .lineLimit(1)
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
        .animation(DishMotion.pressOut, value: tile.id)
    }

    private func controlsRow(state: TVAllAppsPageState) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s4) {
                ForEach(state.filters) { chip in
                    Button(chip.title) { selectedFilter = chip.kind }
                        .buttonStyle(TVActionButtonStyle(emphasis: chip.selected ? .filled : .subtle, compact: true))
                }
                Button(state.sortButtonTitle, action: cycleSort)
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                Button(words.refreshLibraryAction) { libraryStore.refreshGameLibrary(for: pcId, force: true) }
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            }
        }
        .focusSection()
    }

    private func libraryCard(
        tile: TVPlayTileItem,
        screen: PcScreenFact?,
        aspectRatio: CGFloat,
        fetchArt: @escaping DishArtworkFetcher
    ) -> some View {
        let closeAction: (@MainActor () -> Void)? = tvTileCanClose(tile)
            ? { @MainActor in closingApp = (id: tile.appId, name: tile.title) }
            : nil
        return TVPlayTileCard(
            tile: tile,
            aspectRatio: aspectRatio,
            fetchArt: fetchArt,
            onPlay: { requestPlay(appId: tile.appId) },
            playMenuTitle: tvResolvePlayCta(screen: screen, appId: tile.appId, words: words),
            onOpenDetail: { openDetail(appId: tile.appId) },
            onCloseApp: closeAction,
            action: { openDetail(appId: tile.appId) }
        )
        .focused($focusedAppId, equals: tile.appId)
    }

    private func requestPlay(appId: String) {
        if case let .openJoinChoice(joinPcId, joinAppId) = playStore.requestPlay(appId: appId, on: pcId) {
            shell.openMultiStreamJoin(pcId: joinPcId, appId: joinAppId)
        }
    }

    private func clearFilter() {
        searchQuery = ""
        selectedFilter = .all
    }

    private func cycleSort() {
        selectedSort = tvNextLibrarySort(after: selectedSort)
    }

    private func openDetail(appId: String) {
        if shell.selectedTab == .home {
            shell.homePath.append(.gameDetail(pcId: pcId, appId: appId))
        } else {
            shell.connectionsPath.append(.gameDetail(pcId: pcId, appId: appId))
        }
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
