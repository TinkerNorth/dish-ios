// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Actions raised from `GameLibraryPage` cards and context menus (`D-104`).
enum GameLibraryCardAction: Hashable, Sendable {
    case play(appId: String)
    case openDetail(appId: String)
    case closeApp(appId: String)
}

/// One filter chip along the top of `GameLibraryPage`.
struct LibraryFilterChipState: Equatable, Identifiable {
    let filter: LibraryFilterKind
    let title: String
    let selected: Bool
    let fill: Color
    let ink: Color
    let border: Color

    var id: LibraryFilterKind {
        filter
    }
}

/// One sort choice in `GameLibraryPage`'s toolbar Sort menu.
struct LibrarySortOptionState: Equatable, Identifiable {
    let order: LibrarySortOrder
    let title: String
    let selected: Bool

    var id: LibrarySortOrder {
        order
    }
}

/// Compact metadata pill drawn in the corner of a library poster or launcher card
/// (strictly capped at max 2 pills per card per `D-104`).
struct LibraryCardPillState: Equatable, Identifiable {
    let id: String
    let text: String
    let fill: Color
    let ink: Color
}

/// One game poster (`2:3`) or pinned launcher (`16:9`) card in `GameLibraryPage`.
struct GameLibraryCardState: Equatable, Identifiable {
    let id: String
    let title: String
    let symbol: String
    let isBigPicture: Bool
    let isWidescreen: Bool
    let sourceBadge: String?
    let artworkRequest: AppArtworkRequest?
    let pills: [LibraryCardPillState]
    let closeConfirm: CloseAppConfirmState?
    let menu: RowActionsState<GameLibraryCardAction>
    let accessibilityLabel: String
}

/// Complete pure UI state for `GameLibraryPage` (`D-104`).
struct GameLibraryPageState: Equatable {
    let pcId: String
    let title: String
    let subtitle: String
    let searchPrompt: String
    let scanningText: String?
    let refreshTitle: String
    let sortTitle: String
    let sortOptions: [LibrarySortOptionState]
    let filters: [LibraryFilterChipState]
    let pinnedLaunchers: [GameLibraryCardState]
    let posterGames: [GameLibraryCardState]
    let emptyTitle: String?
    let clearFiltersTitle: String?
    let hasPinnedLaunchers: Bool
    let hasPosterGames: Bool
    let showsEmptyState: Bool
    let pageInset: CGFloat
    let launcherCardWidth: CGFloat
}

func gameLibraryPageState(
    pcId: String,
    paired: [ConnectionFact],
    apps: [ScreenAppDto],
    customSettingsAppIds: Set<String>,
    scanning: Bool,
    searchQuery: String,
    selectedFilter: LibraryFilterKind,
    selectedSort: LibrarySortOrder,
    screenPcs: [PcScreenFact] = [],
    window: WindowFacts = .phone,
    words: L10n = .app
) -> GameLibraryPageState {
    let screenFact = screenPcs.first { $0.id == pcId }
    let pcName = paired.first(where: { $0.id == pcId }).map(connectionTitle) ?? words.libraryTitle
    let filtered = GameLibraryFormatting.filterAndSort(
        apps,
        searchQuery: searchQuery,
        filter: selectedFilter,
        sort: selectedSort,
        customAppIds: customSettingsAppIds
    )
    let cards = makeLibraryCardGroups(
        filtered: filtered,
        pcId: pcId,
        customIds: customSettingsAppIds,
        screenFact: screenFact,
        words: words
    )
    let hasActiveFilter = selectedFilter != .all || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let isEmpty = cards.pinned.isEmpty && cards.posters.isEmpty
    let launcherCardWidth = min(
        DishSize.iPadHomeColumn,
        max(DishSize.posterCardMinWidth + DishSpace.s12, window.widthPoints - window.pageInset * 2 - DishSpace.s8)
    )
    return GameLibraryPageState(
        pcId: pcId,
        title: pcName,
        subtitle: words.appsCount(filtered.count),
        searchPrompt: words.searchLibraryPlaceholder,
        scanningText: scanning ? words.scanningLibraryStatus : nil,
        refreshTitle: words.refreshLibraryAction,
        sortTitle: words.sortLabel,
        sortOptions: librarySortOptions(selected: selectedSort, words: words),
        filters: libraryFilterChips(apps: apps, customIds: customSettingsAppIds, selected: selectedFilter, words: words),
        pinnedLaunchers: cards.pinned,
        posterGames: cards.posters,
        emptyTitle: isEmpty ? words.noMatchingApps : nil,
        clearFiltersTitle: (isEmpty && hasActiveFilter) ? words.clearFiltersAction : nil,
        hasPinnedLaunchers: !cards.pinned.isEmpty,
        hasPosterGames: !cards.posters.isEmpty,
        showsEmptyState: isEmpty,
        pageInset: window.pageInset,
        launcherCardWidth: launcherCardWidth
    )
}

private func makeLibraryCardGroups(
    filtered: [ScreenAppDto],
    pcId: String,
    customIds: Set<String>,
    screenFact: PcScreenFact?,
    words: L10n
) -> (pinned: [GameLibraryCardState], posters: [GameLibraryCardState]) {
    let launchers = filtered.filter(GameLibraryFormatting.isWidescreenLauncher)
    let games = filtered.filter { !GameLibraryFormatting.isWidescreenLauncher($0) }
    let pinned = launchers.map {
        makeLibraryCard($0, pcId: pcId, isWidescreen: true, customIds: customIds, screenFact: screenFact, words: words)
    }
    let posters = games.map {
        makeLibraryCard($0, pcId: pcId, isWidescreen: false, customIds: customIds, screenFact: screenFact, words: words)
    }
    return (pinned, posters)
}

private func librarySortOptions(selected: LibrarySortOrder, words: L10n) -> [LibrarySortOptionState] {
    let entries: [(LibrarySortOrder, String)] = [
        (.recommended, words.defaultBadge),
        (.recentlyPlayed, words.sortRecentlyPlayed),
        (.mostPlayed, words.sortMostPlayed),
        (.nameAscending, words.sortNameAscending)
    ]
    return entries.map { order, title in
        LibrarySortOptionState(order: order, title: title, selected: order == selected)
    }
}

private func libraryFilterChips(
    apps: [ScreenAppDto],
    customIds: Set<String>,
    selected: LibraryFilterKind,
    words: L10n
) -> [LibraryFilterChipState] {
    var kinds: [(LibraryFilterKind, String)] = [
        (.all, words.filterAll),
        (.installed, words.filterInstalled)
    ]
    if apps.contains(where: { $0.running && $0.id != ScreenDecisions.desktopAppId }) {
        kinds.append((.running, words.appRunning))
    }
    for source in GameLibraryFormatting.distinctSources(in: apps) {
        if let label = GameLibraryFormatting.sourceDisplayName(source, words: words) {
            kinds.append((.source(source), label))
        }
    }
    if !customIds.isEmpty {
        kinds.append((.customSettings, words.filterCustomSettings))
    }
    return kinds.map { filter, title in
        let active = filter == selected
        return LibraryFilterChipState(
            filter: filter,
            title: title,
            selected: active,
            fill: active ? DishTheme.primaryFill : DishTheme.surface,
            ink: active ? DishTheme.onPrimaryFill : DishTheme.onSurface,
            border: active ? DishTheme.primary : DishTheme.cardStroke
        )
    }
}

private func makeLibraryCard(
    _ app: ScreenAppDto,
    pcId: String,
    isWidescreen: Bool,
    customIds: Set<String>,
    screenFact: PcScreenFact?,
    words: L10n
) -> GameLibraryCardState {
    let display = appDisplayName(kind: app.kind, rawName: app.name, words: words)
    let isDesktop = app.id == ScreenDecisions.desktopAppId || app.kind == "desktop"
    let icon = appIcon(for: app.kind)
    let symbol: String = switch icon {
    case let .symbol(name): name
    case .bigPicture: DishSymbol.appGeneric
    }
    let viewerCount = screenFact.map(multiStreamViewerCount) ?? 1
    let playTitle = resolvePlayCta(pc: screenFact, appId: app.id, words: words).title
    return GameLibraryCardState(
        id: app.id,
        title: display.name,
        symbol: symbol,
        isBigPicture: icon == .bigPicture,
        isWidescreen: isWidescreen,
        sourceBadge: GameLibraryFormatting.sourceDisplayName(app.source, words: words),
        artworkRequest: resolveLibraryArtwork(app: app, pcId: pcId, isWidescreen: isWidescreen, isDesktop: isDesktop),
        pills: buildCardPills(app: app, isDesktop: isDesktop, hasCustom: customIds.contains(app.id), words: words),
        closeConfirm: libraryCardCloseConfirm(
            app: app,
            displayName: display.name,
            isDesktop: isDesktop,
            viewerCount: viewerCount,
            words: words
        ),
        menu: buildLibraryCardMenu(app: app, isDesktop: isDesktop, playTitle: playTitle, words: words),
        accessibilityLabel: display.name
    )
}

private func resolveLibraryArtwork(
    app: ScreenAppDto,
    pcId: String,
    isWidescreen: Bool,
    isDesktop: Bool
) -> AppArtworkRequest? {
    guard !isDesktop else { return nil }
    let preferredKind: AppArtKind = isWidescreen ? .hero : .cover
    let fallbackKind: AppArtKind = isWidescreen ? .cover : .hero
    let resolvedKind: AppArtKind? = if app.hasArtwork(for: preferredKind) {
        preferredKind
    } else if app.hasArtwork(for: fallbackKind) {
        fallbackKind
    } else {
        nil
    }
    return resolvedKind.map { kind in
        AppArtworkRequest(
            pcId: pcId,
            appId: app.id,
            kind: kind,
            etag: app.artworkEtag(for: kind),
            maxPixelSize: isWidescreen ? 640 : 480
        )
    }
}

private func libraryCardCloseConfirm(
    app: ScreenAppDto,
    displayName: String,
    isDesktop: Bool,
    viewerCount: Int,
    words: L10n
) -> CloseAppConfirmState? {
    guard app.running, !isDesktop else { return nil }
    return closeAppConfirmState(
        appId: app.id,
        appName: displayName,
        pictureFollowsApp: false,
        activeViewerCount: viewerCount,
        words: words
    )
}

private func buildLibraryCardMenu(
    app: ScreenAppDto,
    isDesktop: Bool,
    playTitle: String,
    words: L10n
) -> RowActionsState<GameLibraryCardAction> {
    var actions = [
        RowActionItem(
            action: GameLibraryCardAction.play(appId: app.id),
            title: playTitle,
            symbol: DishSymbol.resume,
            destructive: false
        ),
        RowActionItem(
            action: GameLibraryCardAction.openDetail(appId: app.id),
            title: words.gameSettingsTitle,
            symbol: DishSymbol.quality,
            destructive: false
        )
    ]
    if app.running, !isDesktop {
        actions.append(RowActionItem(
            action: GameLibraryCardAction.closeApp(appId: app.id),
            title: words.closeAppAction,
            symbol: DishSymbol.closeApp,
            destructive: true
        ))
    }
    return RowActionsState(actions: actions)
}

private func buildCardPills(
    app: ScreenAppDto,
    isDesktop: Bool,
    hasCustom: Bool,
    words: L10n
) -> [LibraryCardPillState] {
    var pills: [LibraryCardPillState] = []
    if app.running, !isDesktop {
        pills.append(LibraryCardPillState(id: "running", text: words.appRunning, fill: DishTheme.success, ink: DishTheme.onPrimary))
    }
    if hasCustom, pills.count < 2 {
        pills.append(LibraryCardPillState(id: "custom", text: words.customBadge, fill: DishTheme.primaryFill, ink: DishTheme.onPrimaryFill))
    }
    if app.hdrSupported == true, pills.count < 2 {
        pills.append(LibraryCardPillState(id: "hdr", text: words.hdrLabel, fill: DishTheme.surfaceFloating, ink: DishTheme.onSurface))
    }
    if let source = GameLibraryFormatting.sourceDisplayName(app.source, words: words), pills.count < 2 {
        pills.append(LibraryCardPillState(id: "source", text: source, fill: DishTheme.surfaceFloating, ink: DishTheme.onSurface))
    }
    return pills
}
