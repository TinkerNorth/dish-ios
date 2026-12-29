// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// D-104 dedicated rich offline game library page (`Page.gameLibrary(pcId)`):
/// search bar, filter chips, sort menu, pinned `16:9` widescreen launcher strip,
/// responsive `2:3` poster grid with authenticated `AppArtworkCache` box-art and
/// deterministic typographic fallbacks, tap to open `GameDetailSheet`, and
/// context menus for `Play`, `Game settings`, and `Close app`.
struct GameLibraryPage: View {
    let pcId: String

    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlaySessionStore.self) private var playStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window

    @State private var searchQuery = ""
    @State private var selectedFilter: LibraryFilterKind = .all
    @State private var selectedSort: LibrarySortOrder = .recommended
    @State private var closingApp: CloseAppConfirmState?

    var body: some View {
        let state = gameLibraryPageState(
            pcId: pcId,
            paired: connectionsStore.pairedConnectionsWithoutLatency,
            apps: libraryStore.libraryApps(for: pcId),
            customSettingsAppIds: libraryStore.customSettingsAppIds(for: pcId),
            scanning: libraryStore.isScanningLibrary(for: pcId),
            searchQuery: searchQuery,
            selectedFilter: selectedFilter,
            selectedSort: selectedSort,
            screenPcs: playStore.homePlayCardsFacts.pcs,
            window: window
        )
        GameLibraryPageBody(
            state: state,
            searchQuery: $searchQuery,
            fetchArt: makeArtworkFetcher(),
            selectFilter: selectFilter,
            selectSort: selectSort,
            clearFilters: clearFilters,
            refresh: refreshLibrary,
            refreshAsync: refreshLibraryAsync,
            act: { performCardAction($0, state: state) }
        )
        .modifier(CloseAppDialog(state: $closingApp) { appId in
            playStore.performScreen(.closeApp(appId), on: pcId)
        })
        .onAppear(perform: appear)
    }

    private func appear() {
        libraryStore.refreshGameLibrary(for: pcId, force: false)
    }

    private func refreshLibrary() {
        libraryStore.refreshGameLibrary(for: pcId, force: true)
    }

    private func refreshLibraryAsync() async {
        await libraryStore.refreshGameLibraryAsync(for: pcId, force: true)
    }

    private func selectFilter(_ filter: LibraryFilterKind) {
        selectedFilter = filter
    }

    private func selectSort(_ order: LibrarySortOrder) {
        selectedSort = order
    }

    private func clearFilters() {
        searchQuery = ""
        selectedFilter = .all
    }

    private func performCardAction(_ action: GameLibraryCardAction, state: GameLibraryPageState) {
        switch action {
        case let .play(appId):
            if case let .openJoinChoice(joinPcId, joinAppId) = playStore.requestPlay(appId: appId, on: pcId) {
                navigation.send(.openSheet(.multiStreamJoin(pcId: joinPcId, appId: joinAppId)))
            }
        case let .openDetail(appId):
            navigation.send(.openSheet(.gameDetail(pcId: pcId, appId: appId)))
        case let .closeApp(appId):
            closingApp = (state.pinnedLaunchers + state.posterGames).first { $0.id == appId }?.closeConfirm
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

struct GameLibraryPageBody: View {
    let state: GameLibraryPageState
    @Binding var searchQuery: String
    var fetchArt: DishArtworkFetcher = noOpArtworkFetcher
    let selectFilter: @MainActor (LibraryFilterKind) -> Void
    let selectSort: @MainActor (LibrarySortOrder) -> Void
    let clearFilters: @MainActor () -> Void
    let refresh: @MainActor () -> Void
    var refreshAsync: (@MainActor () async -> Void)?
    let act: @MainActor (GameLibraryCardAction) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DishSpace.s8) {
                filterStrip
                if let scanning = state.scanningText {
                    scanningBanner(scanning)
                }
                if state.hasPinnedLaunchers {
                    pinnedLaunchersRow
                }
                if state.hasPosterGames {
                    posterGrid
                }
                if state.showsEmptyState, let emptyTitle = state.emptyTitle {
                    emptyView(title: emptyTitle)
                }
            }
            .padding(state.pageInset)
            .frame(maxWidth: DishSize.contentMaxGrid)
            .frame(maxWidth: .infinity)
        }
        .background(DishTheme.background)
        .searchable(text: $searchQuery, prompt: Text(state.searchPrompt))
        .refreshable { await performRefreshAsync() }
        .navigationTitle(state.title)
        .navigationSubtitle(state.subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                sortMenu
                Button(action: refresh) {
                    Image(systemName: DishSymbol.rescan)
                }
                .accessibilityLabel(Text(state.refreshTitle))
            }
        }
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s3) {
                ForEach(state.filters) { chip in
                    Button { selectFilter(chip.filter) } label: {
                        Text(chip.title)
                            .font(DishFont.detail)
                            .foregroundStyle(chip.ink)
                            .padding(.horizontal, DishSpace.s6)
                            .padding(.vertical, DishSpace.s3)
                            .background(Capsule().fill(chip.fill))
                            .overlay(Capsule().strokeBorder(chip.border, lineWidth: DishSize.cardHairline))
                    }
                    .buttonStyle(.capsule)
                    .accessibilityAddTraits(chip.selected ? .isSelected : [])
                }
            }
        }
    }

    private func scanningBanner(_ text: String) -> some View {
        HStack(spacing: DishSpace.s4) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
        }
    }

    private var pinnedLaunchersRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.cardGap) {
                ForEach(state.pinnedLaunchers) { card in
                    LibraryArtworkCard(card: card, fetchArt: fetchArt, act: act)
                        .frame(width: state.launcherCardWidth)
                }
            }
        }
    }

    private func performRefreshAsync() async {
        if let refreshAsync {
            await refreshAsync()
        } else {
            refresh()
        }
    }

    private var posterGrid: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: DishSize.posterCardMinWidth), spacing: DishSpace.cardGap)],
            spacing: DishSpace.cardGap
        ) {
            ForEach(state.posterGames) { card in
                LibraryArtworkCard(card: card, fetchArt: fetchArt, act: act)
            }
        }
    }

    private func emptyView(title: String) -> some View {
        VStack(spacing: DishSpace.s6) {
            ContentUnavailableView(title, systemImage: DishSymbol.library)
            if let clearTitle = state.clearFiltersTitle {
                Button(clearTitle, action: clearFilters)
                    .buttonStyle(DishCardActionStyle(emphasis: .tonal))
                    .frame(maxWidth: DishSize.iPadHomeColumn)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DishSpace.s12)
    }

    private var sortMenu: some View {
        Menu {
            ForEach(state.sortOptions) { option in
                Button { selectSort(option.order) } label: {
                    if option.selected {
                        Label(option.title, systemImage: DishSymbol.check)
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            Image(systemName: DishSymbol.sort)
        }
        .accessibilityLabel(Text(state.sortTitle))
    }
}

private struct LibraryArtworkCard: View {
    let card: GameLibraryCardState
    let fetchArt: DishArtworkFetcher
    let act: @MainActor (GameLibraryCardAction) -> Void

    private var aspectRatio: CGFloat {
        card.isWidescreen ? (16.0 / 9.0) : (2.0 / 3.0)
    }

    var body: some View {
        Button { act(.openDetail(appId: card.id)) } label: {
            ZStack(alignment: .bottomLeading) {
                DishArtworkView(request: card.artworkRequest, contentMode: .fill, fetch: fetchArt) {
                    DishArtworkFallbackTile(
                        appId: card.id,
                        title: card.title,
                        symbol: card.symbol,
                        isBigPicture: card.isBigPicture,
                        sourceBadge: card.sourceBadge
                    )
                }
                LinearGradient(
                    colors: [DishTheme.artTopScrim, .clear],
                    startPoint: .top,
                    endPoint: .center
                )
                LinearGradient(
                    colors: [.clear, DishTheme.artScrim],
                    startPoint: .center,
                    endPoint: .bottom
                )
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    if !card.pills.isEmpty {
                        HStack(spacing: DishSpace.s2) {
                            ForEach(card.pills) { pill in
                                Text(pill.text)
                                    .font(DishFont.caption)
                                    .foregroundStyle(pill.ink)
                                    .padding(.horizontal, DishSpace.s3)
                                    .padding(.vertical, DishSpace.s1)
                                    .background(Capsule().fill(pill.fill))
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Text(card.title)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.artOnScrim)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .padding(DishSpace.s5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            .aspectRatio(aspectRatio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: DishSize.tileCorner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.tileCorner, style: .continuous)
                    .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.cardHairline)
            )
        }
        .buttonStyle(.card)
        .modifier(CardContextMenu(state: card.menu, perform: act))
        .accessibilityLabel(Text(card.accessibilityLabel))
        .accessibilityIdentifier("library.card.\(card.id)")
    }
}
