// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation
import SwiftUI

/// One metadata row displayed in `GameDetailSheet` (`D-104`).
struct GameMetadataRowState: Equatable, Identifiable {
    let id: String
    let label: String
    let value: String
}

/// Complete pure UI state for `GameDetailSheet` (`D-103`, `D-104`).
struct GameDetailSheetState: Equatable {
    let pcId: String
    let appId: String
    let title: String
    let subtitle: String
    let doneTitle: String
    let playTitle: String
    let closeTitle: String?
    let closeConfirm: CloseAppConfirmState?
    let symbol: String
    let isBigPicture: Bool
    let sourceBadge: String?
    let heroRequest: AppArtworkRequest?
    let logoRequest: AppArtworkRequest?
    let metadataRows: [GameMetadataRowState]
    let settingsTitle: String
    let settingsFooter: String
    let quickSettings: StreamQuickSettingsState
    let hasMetadata: Bool
}

func gameDetailSheetState(
    pcId: String,
    appId: String,
    paired: [ConnectionFact],
    apps: [ScreenAppDto],
    resolvedSettings: StreamQuickSettings,
    sparseOverrides: SparseStreamSettings,
    inheritedSettings: StreamQuickSettings,
    displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
    capabilities: StreamCapabilityGate? = nil,
    screenPcs: [PcScreenFact] = [],
    now: Date = Date(),
    words: L10n = .app
) -> GameDetailSheetState {
    let screenFact = screenPcs.first { $0.id == pcId }
    let pc = paired.first(where: { $0.id == pcId })
    let app = apps.first(where: { $0.id == appId })
    let display = appDisplayName(kind: app?.kind ?? "game", rawName: app?.name ?? appId, words: words)
    let isDesktop = appId == ScreenDecisions.desktopAppId || app?.kind == "desktop"
    let art = resolveDetailArtwork(pcId: pcId, appId: appId, app: app, isDesktop: isDesktop)
    let metadata = buildGameMetadataRows(app: app, now: now, words: words)
    let icon = appIcon(for: app?.kind ?? "game")
    let quick = streamQuickSettingsState(
        current: resolvedSettings,
        display: displayMetrics,
        capabilities: capabilities,
        sparseOverrides: sparseOverrides,
        inherited: inheritedSettings,
        isSatellite: pc?.kind != .moonlight,
        titleOverride: words.gameSettingsTitle,
        words: words
    )
    let running = app?.running == true && !isDesktop
    return GameDetailSheetState(
        pcId: pcId,
        appId: appId,
        title: display.name,
        subtitle: pc.map(connectionTitle) ?? words.pc,
        doneTitle: words.done,
        playTitle: resolvePlayCta(pc: screenFact, appId: appId, words: words).title,
        closeTitle: running ? words.closeAppAction : nil,
        closeConfirm: detailCloseConfirm(running: running, appId: appId, name: display.name, screenFact: screenFact, words: words),
        symbol: detailSymbolName(for: icon),
        isBigPicture: icon == .bigPicture,
        sourceBadge: GameLibraryFormatting.sourceDisplayName(app?.source, words: words),
        heroRequest: art.hero,
        logoRequest: art.logo,
        metadataRows: metadata,
        settingsTitle: words.gameSettingsTitle,
        settingsFooter: words.appliesOnNextLaunch,
        quickSettings: quick,
        hasMetadata: !metadata.isEmpty
    )
}

private func detailCloseConfirm(
    running: Bool,
    appId: String,
    name: String,
    screenFact: PcScreenFact?,
    words: L10n
) -> CloseAppConfirmState? {
    guard running else { return nil }
    return closeAppConfirmState(
        appId: appId,
        appName: name,
        pictureFollowsApp: false,
        activeViewerCount: screenFact.map(multiStreamViewerCount) ?? 1,
        words: words
    )
}

private func detailSymbolName(for icon: AppTileIcon) -> String {
    switch icon {
    case let .symbol(name): name
    case .bigPicture: DishSymbol.appGeneric
    }
}

private func resolveDetailArtwork(
    pcId: String,
    appId: String,
    app: ScreenAppDto?,
    isDesktop: Bool
) -> (hero: AppArtworkRequest?, logo: AppArtworkRequest?) {
    guard !isDesktop, let app else { return (nil, nil) }
    let hero: AppArtworkRequest? = if app.hasArtwork(for: .hero) {
        AppArtworkRequest(
            pcId: pcId,
            appId: appId,
            kind: .hero,
            etag: app.artworkEtag(for: .hero),
            maxPixelSize: 960
        )
    } else if app.hasArtwork(for: .cover) {
        AppArtworkRequest(
            pcId: pcId,
            appId: appId,
            kind: .cover,
            etag: app.artworkEtag(for: .cover),
            maxPixelSize: 960
        )
    } else {
        nil
    }
    let logo: AppArtworkRequest? = if app.hasArtwork(for: .logo) {
        AppArtworkRequest(
            pcId: pcId,
            appId: appId,
            kind: .logo,
            etag: app.artworkEtag(for: .logo),
            maxPixelSize: 480
        )
    } else {
        nil
    }
    return (hero, logo)
}

private func buildGameMetadataRows(
    app: ScreenAppDto?,
    now: Date,
    words: L10n
) -> [GameMetadataRowState] {
    guard let app else { return [] }
    var rows: [GameMetadataRowState] = []
    if let lastPlayed = GameLibraryFormatting.formattedLastPlayed(epochSeconds: app.lastPlayed, now: now) {
        rows.append(GameMetadataRowState(id: "lastPlayed", label: words.lastPlayedLabel, value: lastPlayed))
    }
    if let playtime = GameLibraryFormatting.formattedPlaytime(minutes: app.playtimeMinutes, words: words) {
        rows.append(GameMetadataRowState(id: "playtime", label: words.playtimeLabel, value: playtime))
    }
    if let year = app.releaseYear, year > 0 {
        rows.append(GameMetadataRowState(id: "year", label: words.releaseYearLabel, value: String(year)))
    }
    if !app.genres.isEmpty {
        rows.append(GameMetadataRowState(id: "genres", label: words.genresLabel, value: app.genres.joined(separator: ", ")))
    }
    if let size = GameLibraryFormatting.formattedDiskSize(bytes: app.sizeOnDiskBytes) {
        rows.append(GameMetadataRowState(id: "size", label: words.installSizeLabel, value: size))
    }
    if let source = GameLibraryFormatting.sourceDisplayName(app.source, words: words) {
        rows.append(GameMetadataRowState(id: "source", label: words.sourceLabel, value: source))
    }
    return rows
}
