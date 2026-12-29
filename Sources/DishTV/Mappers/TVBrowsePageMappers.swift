// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation
import SwiftUI

/// Pure derived view state for `TVHomeView`.
package struct TVHomePageState {
    package let lanes: [TVPlayLaneItem]
    package let boundControllers: [ControllerFact]
    package let availableControllers: [ControllerFact]
    package let showNoControllersFooter: Bool
}

package func tvHomePageState(
    paired: [ConnectionFact],
    homeCards: HomePlayCardsFacts,
    wakingPcIds: Set<String>,
    controllers: [ControllerFact],
    macResolver: (String) -> Bool,
    words: L10n = .app
) -> TVHomePageState {
    let lanes = tvPlayLanes(
        paired: paired,
        screenPcs: homeCards.pcs,
        moonlightAppsByPc: homeCards.moonlightAppsByPc,
        wakingPcIds: wakingPcIds,
        macResolver: macResolver,
        words: words
    )
    let physical = controllers.filter { $0.id != onScreenSlotId }
    let bound = physical.filter { $0.destination != nil }
    let available = physical.filter { $0.destination == nil && $0.connected }
    return TVHomePageState(
        lanes: lanes,
        boundControllers: bound,
        availableControllers: available,
        showNoControllersFooter: bound.isEmpty && available.isEmpty && !lanes.isEmpty
    )
}

package func tvTileCanClose(_ tile: TVPlayTileItem) -> Bool {
    tile.isRunning && tile.appId != ScreenDecisions.desktopAppId
}

package func tvTileTitleColor(_ tile: TVPlayTileItem, hasArt: Bool) -> Color {
    if !tile.isEnabled {
        return DishTheme.disabled
    }
    return hasArt ? DishTheme.artOnScrim : DishTheme.onSurface
}

package func tvTileSubtitleColor(hasArt: Bool) -> Color {
    hasArt ? DishTheme.artOnScrim : DishTheme.primary
}

package func tvTileGlyphColor(_ tile: TVPlayTileItem) -> Color {
    tile.isEnabled ? DishTheme.primary : DishTheme.disabled
}

/// Pure derived view state for `TVAllAppsView`.
package struct TVAllAppsPageState {
    package struct FilterChip: Identifiable {
        package let kind: LibraryFilterKind
        package let title: String
        package let selected: Bool
        package var id: LibraryFilterKind {
            kind
        }
    }

    package let pcName: String
    package let screen: PcScreenFact?
    package let focusedTile: TVPlayTileItem?
    package let heroMeta: String
    package let filters: [FilterChip]
    package let sortButtonTitle: String
    package let launchers: [TVPlayTileItem]
    package let posters: [TVPlayTileItem]
    package let isEmpty: Bool
    package let clearFilterTitle: String?
    package let scanning: Bool
}

/// Query inputs for `tvAllAppsPageState` keeping the mapper signature compact (`<= 8` parameters).
package struct TVLibraryQuery {
    package let searchQuery: String
    package let filter: LibraryFilterKind
    package let sort: LibrarySortOrder
    package let focusedAppId: String?

    package init(
        searchQuery: String,
        filter: LibraryFilterKind,
        sort: LibrarySortOrder,
        focusedAppId: String?
    ) {
        self.searchQuery = searchQuery
        self.filter = filter
        self.sort = sort
        self.focusedAppId = focusedAppId
    }
}

package func tvAllAppsPageState(
    pcId: String,
    paired: [ConnectionFact],
    homeCards: HomePlayCardsFacts,
    rawApps: [ScreenAppDto],
    customIds: Set<String>,
    scanning: Bool,
    query: TVLibraryQuery,
    words: L10n = .app
) -> TVAllAppsPageState {
    let pc = paired.first { $0.id == pcId }
    let screen = homeCards.pcs.first { $0.id == pcId }
    let filtered = GameLibraryFormatting.filterAndSort(
        rawApps,
        searchQuery: query.searchQuery,
        filter: query.filter,
        sort: query.sort,
        customAppIds: customIds
    )
    let pcName = tvResolvedPcName(pc: pc, screen: screen, fallback: words.libraryTitle)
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
    let focused = tiles.first { $0.appId == query.focusedAppId } ?? tiles.first
    let heroMeta = focused.map { tile in
        [pcName, tile.sourceBadge, tile.hdrSupported ? words.hdrLabel : nil]
            .compactMap(\.self)
            .joined(separator: lineSeparator)
    } ?? ""
    return TVAllAppsPageState(
        pcName: pcName,
        screen: screen,
        focusedTile: focused,
        heroMeta: heroMeta,
        filters: tvLibraryFilters(rawApps: rawApps, customIds: customIds, selected: query.filter, words: words),
        sortButtonTitle: tvSortButtonTitle(query.sort, words: words),
        launchers: tiles.filter(\.isWidescreen),
        posters: tiles.filter { !$0.isWidescreen },
        isEmpty: tiles.isEmpty,
        clearFilterTitle: query.filter == .all ? nil : words.clearFiltersAction,
        scanning: scanning
    )
}

package func tvCloseAppFallbackTitle(_ name: String?, words: L10n = .app) -> String {
    name ?? words.appStillRunning
}

package func tvNextLibrarySort(after current: LibrarySortOrder) -> LibrarySortOrder {
    let all = LibrarySortOrder.allCases
    let idx = all.firstIndex(of: current) ?? 0
    return all[(idx + 1) % all.count]
}

/// Pure derived view state for `TVGameDetailView`.
package struct TVGameDetailPageState {
    package struct MetadataItem: Identifiable {
        package let label: String
        package let value: String
        package var id: String {
            label
        }
    }

    package let title: String
    package let pcName: String
    package let isDesktop: Bool
    package let isRunning: Bool
    package let isMoonlight: Bool
    package let isBigPicture: Bool
    package let symbol: String
    package let sourceBadge: String?
    package let heroRequest: AppArtworkRequest?
    package let playTitle: String
    package let closeConfirmTitle: String
    package let closeConfirmMessage: String
    package let metadata: [MetadataItem]
}

package func tvGameDetailPageState(
    pcId: String,
    appId: String,
    paired: [ConnectionFact],
    homeCards: HomePlayCardsFacts,
    apps: [ScreenAppDto],
    now: Date,
    words: L10n = .app
) -> TVGameDetailPageState {
    let pc = paired.first { $0.id == pcId }
    let screen = homeCards.pcs.first { $0.id == pcId }
    let app = apps.first { $0.id == appId }
    let pcName = tvResolvedPcName(pc: pc, screen: screen, fallback: words.pc)
    let title = tvResolvedAppTitle(app: app, appId: appId, words: words)
    let isDesktop = appId == ScreenDecisions.desktopAppId || app?.kind == "desktop"
    let heroReq = tvGameHeroArtworkRequest(pcId: pcId, appId: appId, app: app, isDesktop: isDesktop)
    return TVGameDetailPageState(
        title: title,
        pcName: pcName,
        isDesktop: isDesktop,
        isRunning: app?.running == true && !isDesktop,
        isMoonlight: pc?.kind == .moonlight,
        isBigPicture: app?.kind == "steamBigPicture",
        symbol: isDesktop ? DishSymbol.pc : DishSymbol.appGeneric,
        sourceBadge: GameLibraryFormatting.sourceDisplayName(app?.source, words: words),
        heroRequest: heroReq,
        playTitle: tvResolvePlayCta(screen: screen, appId: appId, words: words),
        closeConfirmTitle: words.closeAppConfirmTitle(title),
        closeConfirmMessage: tvCloseAppConfirmMessage(appName: title, screen: screen, words: words),
        metadata: tvGameMetadataItems(app: app, now: now, words: words)
    )
}

/// Pure derived view state for `TVConnectionDetailView`.
package struct TVConnectionDetailPageState {
    package let pc: ConnectionFact?
    package let title: String
    package let statusText: String
    package let statusColor: Color
    package let statusDetail: String
    package let online: Bool
    package let showHereTitle: String
    package let stopButtonTitle: String?
    package let hostPipeline: String
    package let appShortcuts: [TVPlayTileItem]
    package let hasLearnedMac: Bool
    package let waking: Bool
}

package func tvConnectionDetailPageState(
    pcId: String,
    paired: [ConnectionFact],
    found: [ConnectionFact],
    homeCards: HomePlayCardsFacts,
    power: PcPowerFacts,
    words: L10n = .app
) -> TVConnectionDetailPageState {
    let pc = paired.first { $0.id == pcId } ?? found.first { $0.id == pcId }
    let screen = homeCards.pcs.first { $0.id == pcId }
    let title = pc.map { $0.name.isEmpty ? $0.address : $0.name } ?? words.pc
    let status: (text: String, color: Color, online: Bool) =
        pc.map { tvConnectionStatus($0, words: words) } ?? (words.offline, DishTheme.muted, false)
    let primaryLabel = tvResolvePlayCta(screen: screen, appId: nil, words: words)
    let mlApps = homeCards.moonlightAppsByPc[pcId] ?? []
    let apps = pc.map { Array(tvAllApps(pc: $0, screen: screen, moonlightApps: mlApps, words: words).prefix(4)) } ?? []
    let placement = screen?.state?.video.placement ?? .none
    let stopTitle: String? = switch placement {
    case .selfDevice: tvIsMultiStreamPc(screen) ? words.leaveStreamAction : words.stopAction
    case .cast: tvIsMultiStreamPc(screen) ? words.stopCastingAction : words.stopAction
    case .otherDevice, .none: nil
    }
    return TVConnectionDetailPageState(
        pc: pc,
        title: title,
        statusText: status.text,
        statusColor: status.color,
        statusDetail: pc.map { tvConnectionDetail($0, words: words) } ?? "",
        online: status.online,
        showHereTitle: primaryLabel == words.playSection ? words.showHere : primaryLabel,
        stopButtonTitle: stopTitle,
        hostPipeline: tvHostPipelineSummary(screen: screen, words: words),
        appShortcuts: apps,
        hasLearnedMac: power.hasLearnedMac,
        waking: power.isWaking
    )
}

/// Pure helpers for `TVConnectionsView` and `TVAddPcSheet`.
package func tvDeduplicatedFoundConnections(
    found: [ConnectionFact],
    deduplicated: [DeduplicatedHost]
) -> [ConnectionFact] {
    let allowedIds = Set(deduplicated.map(\.id))
    let coveredIps = Set(deduplicated.map(\.ip))
    guard !allowedIds.isEmpty else { return found }
    return found.filter { allowedIds.contains($0.id) || !coveredIps.contains($0.address) }
}

package func tvConnectionRowName(_ pc: ConnectionFact) -> String {
    pc.name.isEmpty ? pc.address : pc.name
}

package func tvAddPcValidationError(_ raw: String, words: L10n = .app) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard case let .invalid(reason) = parseHostAddress(trimmed) else { return nil }
    switch reason {
    case .unbracketedIPv6: return words.ipv6BracketsRequired
    case .invalidPort, .invalidUdpPort: return words.invalidPort
    case .empty, .invalidHost: return words.invalidAddress
    }
}

package func tvCanSubmitAddPc(probing: Bool, address: String) -> Bool {
    !probing && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

private func tvResolvedPcName(pc: ConnectionFact?, screen: PcScreenFact?, fallback: String) -> String {
    if let name = pc?.name, !name.isEmpty {
        return name
    }
    return screen?.pcName ?? fallback
}

private func tvLibraryFilters(
    rawApps: [ScreenAppDto],
    customIds: Set<String>,
    selected: LibraryFilterKind,
    words: L10n
) -> [TVAllAppsPageState.FilterChip] {
    var list: [(LibraryFilterKind, String)] = [(.all, words.filterAll), (.installed, words.filterInstalled)]
    if rawApps.contains(where: { $0.running && $0.id != ScreenDecisions.desktopAppId }) {
        list.append((.running, words.appRunning))
    }
    for source in GameLibraryFormatting.distinctSources(in: rawApps) {
        if let label = GameLibraryFormatting.sourceDisplayName(source, words: words) {
            list.append((.source(source), label))
        }
    }
    if !customIds.isEmpty {
        list.append((.customSettings, words.filterCustomSettings))
    }
    return list.map { .init(kind: $0.0, title: $0.1, selected: selected == $0.0) }
}

private func tvSortButtonTitle(_ sort: LibrarySortOrder, words: L10n) -> String {
    let name: String = switch sort {
    case .recommended: words.defaultBadge
    case .recentlyPlayed: words.sortRecentlyPlayed
    case .mostPlayed: words.sortMostPlayed
    case .nameAscending: words.sortNameAscending
    }
    return [words.sortLabel, name].joined(separator: lineSeparator)
}

private func tvResolvedAppTitle(app: ScreenAppDto?, appId: String, words: L10n) -> String {
    switch app?.kind {
    case "desktop": return words.desktopApp
    case "steamBigPicture": return "Steam Big Picture"
    case "playnite": return "Playnite"
    default:
        if let name = app?.name, !name.isEmpty {
            return name
        }
        return appId == ScreenDecisions.desktopAppId ? words.desktopApp : appId
    }
}

private func tvGameHeroArtworkRequest(pcId: String, appId: String, app: ScreenAppDto?, isDesktop: Bool) -> AppArtworkRequest? {
    guard !isDesktop else { return nil }
    if app?.hasArtwork(for: .hero) == true {
        return AppArtworkRequest(pcId: pcId, appId: appId, kind: .hero, etag: app?.artworkEtag(for: .hero), maxPixelSize: 1280)
    }
    if app?.hasArtwork(for: .cover) == true {
        return AppArtworkRequest(pcId: pcId, appId: appId, kind: .cover, etag: app?.artworkEtag(for: .cover), maxPixelSize: 1280)
    }
    return nil
}

private func tvGameMetadataItems(app: ScreenAppDto?, now: Date, words: L10n) -> [TVGameDetailPageState.MetadataItem] {
    guard let app else { return [] }
    var out: [TVGameDetailPageState.MetadataItem] = []
    if let last = GameLibraryFormatting.formattedLastPlayed(epochSeconds: app.lastPlayed, now: now) {
        out.append(.init(label: words.lastPlayedLabel, value: last))
    }
    if let time = GameLibraryFormatting.formattedPlaytime(minutes: app.playtimeMinutes, words: words) {
        out.append(.init(label: words.playtimeLabel, value: time))
    }
    if let year = app.releaseYear, year > 0 {
        out.append(.init(label: words.releaseYearLabel, value: String(year)))
    }
    if !app.genres.isEmpty {
        out.append(.init(label: words.genresLabel, value: app.genres.joined(separator: ", ")))
    }
    if let size = GameLibraryFormatting.formattedDiskSize(bytes: app.sizeOnDiskBytes) {
        out.append(.init(label: words.installSizeLabel, value: size))
    }
    if let src = GameLibraryFormatting.sourceDisplayName(app.source, words: words) {
        out.append(.init(label: words.sourceLabel, value: src))
    }
    return out
}
