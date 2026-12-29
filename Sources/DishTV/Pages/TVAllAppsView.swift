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

    @Environment(AppModel.self) private var model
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
        let pc = model.pairedConnectionsWithoutLatency.first { $0.id == pcId }
        let screen = model.screenPlayFacts.pcs.first { $0.id == pcId }
        let rawApps = model.libraryApps(for: pcId)
        let customIds = model.customSettingsAppIds(for: pcId)
        let filtered = GameLibraryFormatting.filterAndSort(
            rawApps,
            searchQuery: searchQuery,
            filter: selectedFilter,
            sort: selectedSort,
            customAppIds: customIds
        )
        let pcName = pc?.name.isEmpty == false ? (pc?.name ?? words.libraryTitle) : (screen?.pcName ?? words.libraryTitle)
        let online = pc.map {
            if case .offline = $0.state {
                return false
            }
            return $0.state != .needsPairing
        } ?? (screen?.linkState == .connected)
        let currentAppId = (screen?.state?.video.placement ?? .none) != .none ? screen?.state?.app?.id : nil
        let tiles = tvLibraryTiles(
            pcId: pcId,
            pcName: pcName,
            apps: filtered,
            currentAppId: currentAppId,
            online: online,
            customAppIds: customIds,
            words: words
        )
        let launchers = tiles.filter(\.isWidescreen)
        let posters = tiles.filter { !$0.isWidescreen }
        let focusedTile = tiles.first(where: { $0.appId == focusedAppId }) ?? tiles.first
        let fetchArt = makeArtworkFetcher()

        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s8) {
                if let focusedTile {
                    heroBackdrop(for: focusedTile, pcName: pcName, fetchArt: fetchArt)
                }
                controlsRow(rawApps: rawApps, customIds: customIds)
                if model.isScanningLibrary(for: pcId) {
                    Text(words.scanningLibraryStatus)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
                if !launchers.isEmpty {
                    LazyVGrid(columns: launcherColumns, spacing: DishSpace.s6) {
                        ForEach(launchers) { tile in
                            libraryCard(tile: tile, screen: screen, aspectRatio: 16.0 / 9.0, fetchArt: fetchArt)
                        }
                    }
                    .focusSection()
                }
                if !posters.isEmpty {
                    LazyVGrid(columns: posterColumns, spacing: DishSpace.s6) {
                        ForEach(posters) { tile in
                            libraryCard(tile: tile, screen: screen, aspectRatio: 2.0 / 3.0, fetchArt: fetchArt)
                        }
                    }
                    .focusSection()
                }
                if tiles.isEmpty {
                    let clearAction: (@MainActor () -> Void)? = selectedFilter == .all ? nil : clearFilter
                    TVEmptyStateCard(
                        symbol: DishSymbol.library,
                        title: words.noMatchingApps,
                        bodyText: pcName,
                        actionTitle: selectedFilter == .all ? nil : words.clearFiltersAction,
                        action: clearAction
                    )
                }
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .searchable(text: $searchQuery, prompt: Text(words.searchLibraryPrompt))
        .navigationTitle(pcName)
        .onAppear { model.refreshGameLibrary(for: pcId, force: false) }
        .confirmationDialog(
            words.closeAppConfirmTitle(closingApp?.name ?? words.appStillRunning),
            isPresented: Binding(
                get: { closingApp != nil },
                set: {
                    if !$0 {
                        closingApp = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            if let app = closingApp {
                Button(words.closeAppAction, role: .destructive) {
                    model.closeScreenApp(app.id, on: pcId)
                    closingApp = nil
                }
            }
            Button(words.cancel, role: .cancel) { closingApp = nil }
        } message: {
            Text(tvCloseAppConfirmMessage(appName: closingApp?.name ?? words.appStillRunning, screen: screen, words: words))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.allApps")
    }

    private func heroBackdrop(
        for tile: TVPlayTileItem,
        pcName: String,
        fetchArt: @escaping DishArtworkFetcher
    ) -> some View {
        ZStack(alignment: .bottomLeading) {
            DishArtworkView(request: tile.heroRequest, contentMode: .fill, fetch: fetchArt) {
                DishTheme.surfaceDim
            }
            .id(tile.id)
            .transition(.opacity)
            LinearGradient(
                colors: [.clear, DishTheme.artScrim],
                startPoint: .top,
                endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Text(tile.title)
                    .font(DishFont.title)
                    .foregroundStyle(DishTheme.artOnScrim)
                    .lineLimit(1)
                let meta = [pcName, tile.sourceBadge, tile.hdrSupported ? words.hdrLabel : nil]
                    .compactMap(\.self)
                    .joined(separator: lineSeparator)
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

    private func controlsRow(rawApps: [ScreenAppDto], customIds: Set<String>) -> some View {
        var filters: [(LibraryFilterKind, String)] = [
            (.all, words.filterAll),
            (.installed, words.filterInstalled)
        ]
        if rawApps.contains(where: { $0.running && $0.id != ScreenDecisions.desktopAppId }) {
            filters.append((.running, words.appRunning))
        }
        for source in GameLibraryFormatting.distinctSources(in: rawApps) {
            if let label = GameLibraryFormatting.sourceDisplayName(source, words: words) {
                filters.append((.source(source), label))
            }
        }
        if !customIds.isEmpty {
            filters.append((.customSettings, words.filterCustomSettings))
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s4) {
                ForEach(filters, id: \.0) { kind, title in
                    Button(title) { selectedFilter = kind }
                        .buttonStyle(TVActionButtonStyle(emphasis: selectedFilter == kind ? .filled : .subtle, compact: true))
                }
                Button(sortButtonTitle, action: cycleSort)
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                Button(words.refreshLibraryAction) { model.refreshGameLibrary(for: pcId, force: true) }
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
        let canClose = tile.isRunning && tile.appId != ScreenDecisions.desktopAppId
        let closeAction: (@MainActor () -> Void)? = canClose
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
        if case let .openJoinChoice(joinPcId, joinAppId) = model.requestPlay(appId: appId, on: pcId) {
            shell.openMultiStreamJoin(pcId: joinPcId, appId: joinAppId)
        }
    }

    private func clearFilter() {
        searchQuery = ""
        selectedFilter = .all
    }

    private var sortButtonTitle: String {
        let name: String = switch selectedSort {
        case .recommended: words.defaultBadge
        case .recentlyPlayed: words.sortRecentlyPlayed
        case .mostPlayed: words.sortMostPlayed
        case .nameAscending: words.sortNameAscending
        }
        return [words.sortLabel, name].joined(separator: lineSeparator)
    }

    private func cycleSort() {
        let all = LibrarySortOrder.allCases
        let idx = all.firstIndex(of: selectedSort) ?? 0
        selectedSort = all[(idx + 1) % all.count]
    }

    private func openDetail(appId: String) {
        if shell.selectedTab == .home {
            shell.homePath.append(.gameDetail(pcId: pcId, appId: appId))
        } else {
            shell.connectionsPath.append(.gameDetail(pcId: pcId, appId: appId))
        }
    }

    private func makeArtworkFetcher() -> DishArtworkFetcher {
        let appModel = model
        return { request, etag in
            await appModel.fetchAppArtworkBytes(
                pcId: request.pcId,
                appId: request.appId,
                kind: request.kind,
                ifNoneMatch: etag
            )
        }
    }
}
