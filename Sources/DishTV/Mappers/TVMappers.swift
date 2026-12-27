// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// One widescreen 16:9 app card in an Apple TV Play Lane (`D-97`).
package struct TVPlayTileItem: Equatable, Identifiable {
    package let id: String
    package let appId: String
    package let pcId: String
    package let title: String
    package let symbol: String
    package let isBigPicture: Bool
    package let isAllApps: Bool
    package let isRunning: Bool
    package let isSelected: Bool
    package let isEnabled: Bool
    package let subtitle: String?
    package let accessibilityLabel: String
}

/// Trailing contextual action on a PC Play Lane header (`Wake PC`, `Stop`, `Connect`, `Pair`).
package enum TVLaneHeaderAction: Equatable {
    case wake(pcId: String, waking: Bool)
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
    wakingPcIds: Set<String>,
    macResolver: (String) -> Bool,
    words: L10n = .app
) -> [TVPlayLaneItem] {
    let screenById = Dictionary(uniqueKeysWithValues: screenPcs.map { ($0.id, $0) })
    return paired.map { pc in
        let screen = screenById[pc.id]
        let pcName = pc.name.isEmpty ? pc.address : pc.name
        let status = tvConnectionStatus(pc, words: words)
        let hasMac = macResolver(pc.id)
        let isWaking = wakingPcIds.contains(pc.id)
        let isOffline = isConnectionOffline(pc.state)
        let tiles = tvLaneTiles(
            pc: pc,
            screen: screen,
            pcName: pcName,
            online: status.online,
            canWake: isOffline && hasMac,
            words: words
        )
        let headerAction = tvLaneHeaderAction(
            pc: pc,
            screen: screen,
            hasMac: hasMac,
            waking: isWaking
        )
        return TVPlayLaneItem(
            id: pc.id,
            pcName: pcName,
            detail: tvConnectionDetail(pc, words: words),
            statusText: isWaking ? words.wakingPcStatus : status.text,
            statusColor: isWaking ? DishTheme.primary : status.color,
            isOnline: status.online,
            tiles: tiles,
            headerAction: headerAction,
            canWakeOnPlay: isOffline && hasMac
        )
    }
}

/// Pure mapper producing all apps for `TVAllAppsView` box-art library grid.
package func tvAllApps(
    pc: ConnectionFact?,
    screen: PcScreenFact?,
    words: L10n = .app
) -> [TVPlayTileItem] {
    guard let pcId = pc?.id ?? screen?.id else { return [] }
    let pcName = pc?.name.isEmpty == false ? (pc?.name ?? pcId) : (screen?.pcName ?? pcId)
    let entries = tvEffectiveApps(screen: screen, words: words)
    let online = pc.map { !isConnectionOffline($0.state) && $0.state != .needsPairing } ?? (screen?.linkState == .connected)
    let currentAppId = (screen?.state?.video.placement ?? .none) != .none ? screen?.state?.app?.id : nil
    return entries.map { entry in
        TVPlayTileItem(
            id: "\(pcId):\(entry.id)",
            appId: entry.id,
            pcId: pcId,
            title: entry.title,
            symbol: entry.symbol,
            isBigPicture: entry.kind == "steamBigPicture",
            isAllApps: false,
            isRunning: entry.running,
            isSelected: currentAppId == entry.id,
            isEnabled: online,
            subtitle: entry.running ? words.appRunning : nil,
            accessibilityLabel: words.playAppOnPC(entry.title, pcName)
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
        return (words.pair, DishTheme.warning, false)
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
}

private func tvEffectiveApps(screen: PcScreenFact?, words: L10n) -> [TVAppEntry] {
    if let live = screen?.state?.apps, !live.isEmpty {
        return live.map { makeEntry(id: $0.id, kind: $0.kind, rawName: $0.name, running: $0.running && $0.kind != "desktop", words: words) }
    }
    if let remembered = screen?.rememberedApps, !remembered.isEmpty {
        return remembered.map { makeEntry(id: $0.id, kind: $0.kind, rawName: $0.name, running: false, words: words) }
    }
    return [makeEntry(id: ScreenDecisions.desktopAppId, kind: "desktop", rawName: words.desktopApp, running: false, words: words)]
}

private func makeEntry(id: String, kind: String, rawName: String, running: Bool, words: L10n) -> TVAppEntry {
    let title: String = switch kind {
    case "desktop": words.desktopApp
    case "steamBigPicture": "Steam Big Picture"
    case "playnite": "Playnite"
    default: rawName.isEmpty ? id : rawName
    }
    let symbol: String = switch kind {
    case "desktop": DishSymbol.pc
    case "playnite": DishSymbol.appPlaynite
    default: DishSymbol.appGeneric
    }
    return TVAppEntry(id: id, kind: kind, title: title, symbol: symbol, running: running)
}

private func tvLaneTiles(
    pc: ConnectionFact,
    screen: PcScreenFact?,
    pcName: String,
    online: Bool,
    canWake: Bool,
    words: L10n
) -> [TVPlayTileItem] {
    let all = tvEffectiveApps(screen: screen, words: words)
    let currentAppId = (screen?.state?.video.placement ?? .none) != .none ? screen?.state?.app?.id : nil
    let enabled = online || canWake
    let capped = all.count > 4 ? Array(all.prefix(3)) : all
    var tiles = capped.map { entry in
        TVPlayTileItem(
            id: "\(pc.id):\(entry.id)",
            appId: entry.id,
            pcId: pc.id,
            title: entry.title,
            symbol: entry.symbol,
            isBigPicture: entry.kind == "steamBigPicture",
            isAllApps: false,
            isRunning: entry.running,
            isSelected: currentAppId == entry.id,
            isEnabled: enabled,
            subtitle: entry.running ? words.appRunning : (canWake ? words.wakePcAction : nil),
            accessibilityLabel: words.playAppOnPC(entry.title, pcName)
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
            isRunning: all.dropFirst(3).contains(where: \.running),
            isSelected: all.dropFirst(3).contains { $0.id == currentAppId },
            isEnabled: true,
            subtitle: nil,
            accessibilityLabel: words.allApps
        ))
    }
    return tiles
}

private func tvLaneHeaderAction(
    pc: ConnectionFact,
    screen: PcScreenFact?,
    hasMac: Bool,
    waking: Bool
) -> TVLaneHeaderAction? {
    if case .needsPairing = pc.state {
        return .pair(pcId: pc.id)
    }
    if isConnectionOffline(pc.state) {
        return hasMac ? .wake(pcId: pc.id, waking: waking) : .reconnect(pcId: pc.id)
    }
    if let placement = screen?.state?.video.placement, placement != .none {
        return .stop(pcId: pc.id)
    }
    return nil
}

private func isConnectionOffline(_ state: ConnectionState) -> Bool {
    if case .offline = state {
        return true
    }
    return false
}
