// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// One app card in an Apple TV Play Lane (`16:9`) or Rich Library (`2:3` poster / `16:9` launcher) (`D-97`, `D-104`).
package struct TVPlayTileItem: Equatable, Identifiable {
    package let id: String
    package let appId: String
    package let pcId: String
    package let title: String
    package let symbol: String
    package let isBigPicture: Bool
    package let isAllApps: Bool
    package let isWidescreen: Bool
    package let isRunning: Bool
    package let isSelected: Bool
    package let isEnabled: Bool
    package let hasCustomSettings: Bool
    package let hdrSupported: Bool
    package let sourceBadge: String?
    package let artworkRequest: AppArtworkRequest?
    package let heroRequest: AppArtworkRequest?
    package let subtitle: String?
    package let accessibilityLabel: String
}

/// Trailing contextual action on a PC Play Lane header (`Wake PC`, `Join stream`,
/// `Return to stream`, `Leave stream`, `Stop casting`, `Stop`, `Connect`, `Pair`).
package enum TVLaneHeaderAction: Equatable {
    case wake(pcId: String, waking: Bool)
    case cancelWake(pcId: String)
    case retryWake(pcId: String)
    case joinStream(pcId: String)
    case returnToStream(pcId: String)
    case leaveStream(pcId: String)
    case stopCasting(pcId: String)
    case stop(pcId: String)
    case reconnect(pcId: String)
    case pair(pcId: String)
}

/// Complete state for one horizontal Play Lane on `TVHomeView` (up to 4 tiles:
/// `Desktop` + top apps, or first 3 + `All apps` when > 4).
package struct TVPlayLaneItem: Equatable, Identifiable {
    package let id: String
    package let pcName: String
    package let detail: String
    package let statusText: String
    package let statusColor: Color
    package let isOnline: Bool
    package let tiles: [TVPlayTileItem]
    package let headerAction: TVLaneHeaderAction?
    package let canWakeOnPlay: Bool
}

/// Pure mapper producing Play Lanes for every paired PC (Satellite + Moonlight/
/// Sunshine/Apollo/Vibepollo/Wolf/Punktfunk) in canonical Connections order.
package func tvPlayLanes(
    paired: [ConnectionFact],
    screenPcs: [PcScreenFact],
    moonlightAppsByPc: [String: [ScreenAppDto]] = [:],
    wakingPcIds: Set<String>,
    macResolver: (String) -> Bool,
    words: L10n = .app
) -> [TVPlayLaneItem] {
    let screenById = Dictionary(uniqueKeysWithValues: screenPcs.map { ($0.id, $0) })
    return paired.map { pc in
        let screen = screenById[pc.id]
        let mlApps = pc.kind == .moonlight ? (moonlightAppsByPc[pc.id] ?? []) : []
        let pcName = pc.name.isEmpty ? pc.address : pc.name
        let status = tvConnectionStatus(pc, words: words)
        let hasMac = macResolver(pc.id) || pc.hasLearnedMac
        let wakePhase = tvEffectiveWakePhase(pc: pc, wakingPcIds: wakingPcIds)
        let isOffline = isConnectionOffline(pc.state)
        let canWake = isOffline && hasMac && pc.record == .paired && wakePhase == .idle
        let tiles = tvLaneTiles(
            pc: pc,
            screen: screen,
            moonlightApps: mlApps,
            pcName: pcName,
            online: status.online,
            canWake: canWake,
            words: words
        )
        let headerAction = tvResolveLaneHeaderAction(
            pc: pc,
            screen: screen,
            moonlightRunning: mlApps.contains(where: \.running),
            hasMac: hasMac,
            wakePhase: wakePhase
        )
        let laneStatus = tvResolvedLaneStatus(
            wakePhase: wakePhase,
            pcName: pcName,
            screen: screen,
            base: status,
            words: words
        )
        return TVPlayLaneItem(
            id: pc.id,
            pcName: pcName,
            detail: tvConnectionDetail(pc, words: words),
            statusText: laneStatus.text,
            statusColor: laneStatus.color,
            isOnline: status.online,
            tiles: tiles,
            headerAction: headerAction,
            canWakeOnPlay: canWake
        )
    }
}

/// Pure mapper producing all apps for `TVAllAppsView` box-art library grid.
package func tvAllApps(
    pc: ConnectionFact?,
    screen: PcScreenFact?,
    moonlightApps: [ScreenAppDto] = [],
    customAppIds: Set<String> = [],
    words: L10n = .app
) -> [TVPlayTileItem] {
    guard let pcId = pc?.id ?? screen?.id else { return [] }
    let pcName = pc?.name.isEmpty == false ? (pc?.name ?? pcId) : (screen?.pcName ?? pcId)
    let entries = tvEffectiveApps(screen: screen, moonlightApps: moonlightApps, words: words)
    let online = pc.map { !isConnectionOffline($0.state) && $0.state != .needsPairing } ?? (screen?.linkState == .connected)
    let currentAppId = (screen?.state?.video.placement ?? .none) != .none
        ? screen?.state?.app?.id
        : moonlightApps.first(where: \.running)?.id
    return entries.map { entry in
        makeTileItem(
            entry: entry,
            pcId: pcId,
            pcName: pcName,
            currentAppId: currentAppId,
            enabled: online,
            subtitle: entry.running ? words.appRunning : nil,
            hasCustomSettings: customAppIds.contains(entry.id),
            words: words
        )
    }
}

/// Rich D-104 mapper for `TVAllAppsView` operating over filtered & sorted `ScreenAppDto` items.
package func tvLibraryTiles(
    pcId: String,
    pcName: String,
    apps: [ScreenAppDto],
    currentAppId: String?,
    online: Bool,
    customAppIds: Set<String>,
    words: L10n = .app
) -> [TVPlayTileItem] {
    apps.filter { !$0.hidden }.map { app in
        let entry = makeEntry(from: app, words: words)
        return makeTileItem(
            entry: entry,
            pcId: pcId,
            pcName: pcName,
            currentAppId: currentAppId,
            enabled: online,
            subtitle: entry.running ? words.appRunning : entry.sourceBadge,
            hasCustomSettings: customAppIds.contains(entry.id),
            words: words
        )
    }
}

/// Pure status summary (`text`, `color`, `online`) for a paired or found PC.
package func tvConnectionStatus(
    _ pc: ConnectionFact,
    words: L10n = .app
) -> (text: String, color: Color, online: Bool) {
    switch pc.state {
    case let .online(latencyMs, _):
        let text = latencyMs > 0
            ? [words.online, words.latency(latencyMs)].joined(separator: lineSeparator)
            : words.online
        return (text, DishTheme.success, true)
    case let .unsteady(latencyMs, _):
        let text = latencyMs > 0
            ? [words.unsteady, words.latency(latencyMs)].joined(separator: lineSeparator)
            : words.unsteady
        return (text, DishTheme.warning, true)
    case .connecting:
        return (words.connecting, DishTheme.primary, false)
    case .needsPairing:
        switch pc.record {
        case .refused:
            return ([words.setupNeedsPairing, words.thePcForgotThisDevice].joined(separator: lineSeparator), DishTheme.warning, false)
        case .unpaired:
            return (words.foundStatus, DishTheme.muted, false)
        case .paired:
            return (words.pair, DishTheme.warning, false)
        }
    case .offline:
        return (words.offline, DishTheme.muted, false)
    }
}

package func tvConnectionDetail(_ pc: ConnectionFact, words: L10n = .app) -> String {
    let kindText: String = switch pc.kind {
    case .satellite:
        pc.satelliteVersion.map(words.satelliteVersion) ?? words.setupSatellite
    case .moonlight:
        words.moonlightHost
    case .bluetooth:
        words.linkBluetooth
    }
    return [kindText, pc.address].filter { !$0.isEmpty }.joined(separator: lineSeparator)
}

/// Read-only `Host pipeline` summary for `TVConnectionDetailView` (`D-95`, `D-97`).
package func tvHostPipelineSummary(screen: PcScreenFact?, words: L10n = .app) -> String {
    guard let screen else { return words.notAvailable }
    var parts: [String] = []
    let video = screen.state?.stream?.video
    let strategy = video?.displayMode ?? screen.hostScreenCapabilities.strategyActive
    if let strategy, !strategy.isEmpty {
        parts.append(strategy.lowercased() == "virtual" ? words.virtualDisplay : words.physicalMonitor)
    }
    if let codec = video?.codec, !codec.isEmpty {
        parts.append(codec.uppercased())
    }
    if video?.isHdr10 == true || screen.hostScreenCapabilities.hdr10Supported {
        parts.append(words.hdr10)
    } else if screen.screenSupported {
        parts.append(words.sdr)
    }
    let audioStrategy = screen.state?.stream?.audio?.soundStrategy ?? screen.hostSoundCapabilities.strategyActive
    if let audioStrategy, !audioStrategy.isEmpty {
        parts.append(audioStrategy.lowercased() == "virtual" ? words.virtualSound : words.sharedSpeakers)
    }
    if let encoder = screen.hostScreenCapabilities.encoderName, !encoder.isEmpty {
        parts.append(encoder)
    }
    if screen.hostScreenCapabilities.softwareEncoder {
        parts.append(words.softwareEncoding)
    }
    return parts.isEmpty ? words.notAvailable : parts.joined(separator: lineSeparator)
}

// MARK: - Private Helpers

private struct TVAppEntry {
    let id: String
    let kind: String
    let title: String
    let symbol: String
    let running: Bool
    let isWidescreen: Bool
    let hasCover: Bool
    let coverEtag: String?
    let hasHero: Bool
    let heroEtag: String?
    let sourceBadge: String?
    let hdrSupported: Bool
}

private struct TVAppInput {
    let id: String
    let kind: String
    let rawName: String
    let running: Bool
    let hasCover: Bool
    let coverEtag: String?
    let hasHero: Bool
    let heroEtag: String?
    let source: String?
    let hdrSupported: Bool
}

private func tvEffectiveApps(
    screen: PcScreenFact?,
    moonlightApps: [ScreenAppDto] = [],
    words: L10n
) -> [TVAppEntry] {
    if let live = screen?.state?.apps {
        let visible = live.filter { !$0.hidden }
        if !visible.isEmpty {
            return visible.map { makeEntry(from: $0, words: words) }
        }
    }
    if let remembered = screen?.rememberedApps, !remembered.isEmpty {
        return remembered.map { app in
            makeEntry(
                TVAppInput(
                    id: app.id,
                    kind: app.kind,
                    rawName: app.name,
                    running: false,
                    hasCover: app.hasArt,
                    coverEtag: app.artEtag,
                    hasHero: false,
                    heroEtag: nil,
                    source: app.source,
                    hdrSupported: app.hdrSupported
                ),
                words: words
            )
        }
    }
    let visibleMoonlight = moonlightApps.filter { !$0.hidden }
    if !visibleMoonlight.isEmpty {
        return visibleMoonlight.map { makeEntry(from: $0, words: words) }
    }
    return [makeEntry(
        TVAppInput(
            id: ScreenDecisions.desktopAppId,
            kind: "desktop",
            rawName: words.desktopApp,
            running: false,
            hasCover: false,
            coverEtag: nil,
            hasHero: false,
            heroEtag: nil,
            source: nil,
            hdrSupported: false
        ),
        words: words
    )]
}

private func makeEntry(from app: ScreenAppDto, words: L10n) -> TVAppEntry {
    makeEntry(
        TVAppInput(
            id: app.id,
            kind: app.kind,
            rawName: app.name,
            running: app.running && app.kind != "desktop",
            hasCover: app.hasArtwork(for: .cover),
            coverEtag: app.artworkEtag(for: .cover),
            hasHero: app.hasArtwork(for: .hero),
            heroEtag: app.artworkEtag(for: .hero),
            source: app.source,
            hdrSupported: app.hdrSupported
        ),
        words: words
    )
}

private func makeEntry(_ input: TVAppInput, words: L10n) -> TVAppEntry {
    let title: String = switch input.kind {
    case "desktop": words.desktopApp
    case "steamBigPicture": "Steam Big Picture"
    case "playnite": "Playnite"
    default: input.rawName.isEmpty ? input.id : input.rawName
    }
    let symbol: String = switch input.kind {
    case "desktop": DishSymbol.pc
    case "playnite": DishSymbol.appPlaynite
    default: DishSymbol.appGeneric
    }
    let widescreen = input.id == ScreenDecisions.desktopAppId
        || input.kind == "desktop"
        || input.kind == "steamBigPicture"
        || input.kind == "playnite"
        || input.kind == "launcher"
    let isDesktop = input.kind == "desktop" || input.id == ScreenDecisions.desktopAppId
    return TVAppEntry(
        id: input.id,
        kind: input.kind,
        title: title,
        symbol: symbol,
        running: input.running,
        isWidescreen: widescreen,
        hasCover: !isDesktop && input.hasCover,
        coverEtag: input.coverEtag,
        hasHero: !isDesktop && input.hasHero,
        heroEtag: input.heroEtag,
        sourceBadge: GameLibraryFormatting.sourceDisplayName(input.source, words: words),
        hdrSupported: input.hdrSupported
    )
}

private func makeTileItem(
    entry: TVAppEntry,
    pcId: String,
    pcName: String,
    currentAppId: String?,
    enabled: Bool,
    subtitle: String?,
    hasCustomSettings: Bool,
    words: L10n
) -> TVPlayTileItem {
    let artRequest: AppArtworkRequest? = resolveTileArtwork(
        entry: entry,
        pcId: pcId,
        preferHero: entry.isWidescreen,
        maxPixelSize: entry.isWidescreen ? 760 : 540
    )
    let heroRequest: AppArtworkRequest? = resolveTileArtwork(
        entry: entry,
        pcId: pcId,
        preferHero: true,
        maxPixelSize: 1280
    )
    return TVPlayTileItem(
        id: "\(pcId):\(entry.id)",
        appId: entry.id,
        pcId: pcId,
        title: entry.title,
        symbol: entry.symbol,
        isBigPicture: entry.kind == "steamBigPicture",
        isAllApps: false,
        isWidescreen: entry.isWidescreen,
        isRunning: entry.running,
        isSelected: currentAppId == entry.id,
        isEnabled: enabled,
        hasCustomSettings: hasCustomSettings,
        hdrSupported: entry.hdrSupported,
        sourceBadge: entry.sourceBadge,
        artworkRequest: artRequest,
        heroRequest: heroRequest,
        subtitle: subtitle,
        accessibilityLabel: words.playAppOnPC(entry.title, pcName)
    )
}

private func resolveTileArtwork(
    entry: TVAppEntry,
    pcId: String,
    preferHero: Bool,
    maxPixelSize: Int
) -> AppArtworkRequest? {
    let candidates: [(available: Bool, kind: AppArtKind, etag: String?)] = preferHero
        ? [(entry.hasHero, .hero, entry.heroEtag), (entry.hasCover, .cover, entry.coverEtag)]
        : [(entry.hasCover, .cover, entry.coverEtag), (entry.hasHero, .hero, entry.heroEtag)]
    guard let match = candidates.first(where: \.available) else { return nil }
    return AppArtworkRequest(pcId: pcId, appId: entry.id, kind: match.kind, etag: match.etag, maxPixelSize: maxPixelSize)
}

private func tvLaneTiles(
    pc: ConnectionFact,
    screen: PcScreenFact?,
    moonlightApps: [ScreenAppDto],
    pcName: String,
    online: Bool,
    canWake: Bool,
    words: L10n
) -> [TVPlayTileItem] {
    let all = tvEffectiveApps(screen: screen, moonlightApps: moonlightApps, words: words)
    let currentAppId = (screen?.state?.video.placement ?? .none) != .none
        ? screen?.state?.app?.id
        : moonlightApps.first(where: \.running)?.id
    let enabled = online || canWake
    let capped = all.count > 4 ? Array(all.prefix(3)) : all
    var tiles = capped.map { entry in
        makeTileItem(
            entry: entry,
            pcId: pc.id,
            pcName: pcName,
            currentAppId: currentAppId,
            enabled: enabled,
            subtitle: entry.running ? words.appRunning : (canWake ? words.wakePcAction : nil),
            hasCustomSettings: false,
            words: words
        )
    }
    if all.count > 4 {
        tiles.append(TVPlayTileItem(
            id: "\(pc.id):all-apps",
            appId: "all-apps",
            pcId: pc.id,
            title: words.allApps,
            symbol: DishSymbol.allApps,
            isBigPicture: false,
            isAllApps: true,
            isWidescreen: true,
            isRunning: all.dropFirst(3).contains(where: \.running),
            isSelected: all.dropFirst(3).contains { $0.id == currentAppId },
            isEnabled: true,
            hasCustomSettings: false,
            hdrSupported: false,
            sourceBadge: nil,
            artworkRequest: nil,
            heroRequest: nil,
            subtitle: nil,
            accessibilityLabel: words.allApps
        ))
    }
    return tiles
}

private func isConnectionOffline(_ state: ConnectionState) -> Bool {
    if case .offline = state {
        return true
    }
    return false
}
