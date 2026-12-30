// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Layer-3 non-`@Observable` coordinator owning D-104 offline rich game library
/// synthesis (Satellite + Moonlight), ETag refresh, cached Moonlight app persistence,
/// and authenticated LAN artwork fetching.
@MainActor
package final class GameLibraryCoordinator {
    private let screen: ScreenSessionManager
    private let network: NetworkStack

    package init(screen: ScreenSessionManager, network: NetworkStack) {
        self.screen = screen
        self.network = network
    }

    func libraryApps(for pcId: String) -> [ScreenAppDto] {
        if ConnectionHub.isMoonlight(pcId) {
            return moonlightLibraryApps(for: pcId)
        }
        let snap = screen.snapshot(for: pcId)
        let liveById = Dictionary(uniqueKeysWithValues: (snap.state?.apps ?? []).map { ($0.id, $0) })
        if !snap.libraryApps.isEmpty {
            return snap.libraryApps.filter { !$0.hidden }.map { app in
                var merged = app
                if let live = liveById[app.id] {
                    merged.running = live.running
                    merged.closing = live.closing
                    merged.closeTimedOut = live.closeTimedOut
                    merged.closeState = live.closeState
                }
                return merged
            }
        }
        if let live = snap.state?.apps, !live.isEmpty {
            return live.filter { !$0.hidden }
        }
        return network.wifi.screenGrants.rememberedApps(for: pcId).map {
            ScreenAppDto(
                id: $0.id,
                kind: $0.kind,
                name: $0.name,
                source: $0.source,
                hasArt: $0.hasArt,
                artEtag: $0.artEtag,
                lastPlayed: $0.lastPlayed,
                playtimeMinutes: $0.playtimeMinutes,
                hdrSupported: $0.hdrSupported
            )
        }
    }

    func moonlightLibraryApps(for pcId: String) -> [ScreenAppDto] {
        let activeId = network.moonlight.activeVideoHostId == pcId ? network.moonlight.activeVideoAppId : nil
        let liveApps = network.moonlight.hostApps[pcId] ?? []
        let sourceApps: [(id: String, title: String, hdr: Bool)] = if !liveApps.isEmpty {
            liveApps.map { ($0.id, $0.title, $0.hdrSupported) }
        } else {
            (network.moonlight.store.host(id: pcId)?.cachedApps ?? []).map { ($0.id, $0.title, $0.hdrSupported) }
        }
        return sourceApps.map { app in
            let isLauncher = app.title.localizedCaseInsensitiveContains("desktop")
                || app.title.localizedCaseInsensitiveContains("steam big picture")
            return ScreenAppDto(
                id: app.id,
                kind: isLauncher ? "launcher" : "game",
                name: app.title,
                running: app.id == activeId,
                source: "moonlight",
                hasArt: true,
                closable: true,
                installed: true,
                hdrSupported: app.hdr
            )
        }
    }

    func buildMoonlightAppsByPc() -> [String: [ScreenAppDto]] {
        var out: [String: [ScreenAppDto]] = [:]
        for row in network.hub.connectionsWithoutLatency where row.kind == .moonlight {
            let apps = moonlightLibraryApps(for: row.id)
            if !apps.isEmpty {
                out[row.id] = apps
            }
        }
        return out
    }

    func isScanningLibrary(for pcId: String) -> Bool {
        if ConnectionHub.isMoonlight(pcId) {
            return false
        }
        return screen.snapshot(for: pcId).scanningLibrary
    }

    func refreshGameLibraryAsync(for pcId: String, force: Bool = false) async {
        if ConnectionHub.isMoonlight(pcId) {
            guard let host = network.moonlight.hostFor(pcId) else { return }
            _ = await network.moonlight.probe(host)
            persistMoonlightAppsIfAvailable(for: pcId)
            return
        }
        _ = await screen.refreshLibrary(for: pcId, force: force)
    }

    func refreshGameLibrary(for pcId: String, force: Bool = false) {
        Task { [weak self] in
            await self?.refreshGameLibraryAsync(for: pcId, force: force)
        }
    }

    func fetchAppArtworkBytes(
        pcId: String,
        appId: String,
        kind: AppArtKind = .cover,
        ifNoneMatch: String? = nil
    ) async -> AppArtworkFetchResult {
        if ConnectionHub.isMoonlight(pcId) {
            guard kind == .cover || kind == .hero else { return AppArtworkFetchResult() }
            let data = await network.moonlight.fetchAppAsset(for: pcId, appId: appId)
            return AppArtworkFetchResult(data: data, etag: nil, notModified: false)
        }
        return await network.wifi.screenRestGateway.fetchScreenAppArt(
            for: pcId,
            appId: appId,
            kind: kind,
            ifNoneMatch: ifNoneMatch
        )
    }

    private func persistMoonlightAppsIfAvailable(for pcId: String) {
        let apps = network.moonlight.hostApps[pcId] ?? []
        guard !apps.isEmpty, var record = network.moonlight.store.host(id: pcId) else { return }
        let mapped = apps.map { RememberedMoonlightApp(id: $0.id, title: $0.title, hdrSupported: $0.hdrSupported) }
        if record.cachedApps != mapped {
            record.cachedApps = mapped
            network.moonlight.store.put(record)
        }
    }
}
