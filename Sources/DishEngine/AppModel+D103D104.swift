// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// D-103 3-tier stream settings cascade (`Global -> Per-PC -> Per-Game -> Live
/// Session`), live mid-stream `POST /api/screen { keep, quickSettings }` &
/// Moonlight Fast Path 3 reconfiguration, and D-104 offline rich game library &
/// authenticated artwork fetching on `AppModel`.
package extension AppModel {

    // MARK: - Display Metrics & Active Picture Target

    var displayMetrics: ScreenDisplayMetrics {
        screen.displayMetrics
    }

    /// Intersects local device hardware capabilities with host capabilities for
    /// `pcId` (Satellite `/api/server/capabilities` or Moonlight `/serverinfo`).
    func streamCapabilityGate(for pcId: String? = nil) -> StreamCapabilityGate {
        guard let pcId else {
            return StreamCapabilityGate.resolve(display: screen.displayMetrics)
        }
        if ConnectionHub.isMoonlight(pcId) {
            return StreamCapabilityGate.resolve(
                display: screen.displayMetrics,
                moonlightCodecSupport: network.moonlight.hostFacts[pcId]?.codecSupport
            )
        }
        return StreamCapabilityGate.resolve(
            display: screen.displayMetrics,
            hostScreen: network.wifi.get(pcId)?.hostScreenCapabilities
        )
    }

    var activePictureStreamPcId: String? {
        network.moonlight.activeVideoHostId ?? screen.activePicturePcId
    }

    var activePictureStreamAppId: String? {
        if network.moonlight.activeVideoHostId != nil {
            return network.moonlight.activeVideoAppId
        }
        guard let pcId = screen.activePicturePcId else { return nil }
        return screen.snapshot(for: pcId).state?.app?.id
    }

    // MARK: - Tier 1: Global Stream Defaults

    var globalStreamDefaults: StreamQuickSettings {
        globalStreamSettings.settings
    }

    func updateGlobalStreamSettings(_ mutate: (inout StreamQuickSettings) -> Void) {
        globalStreamSettings.update(mutate)
    }

    func resetGlobalStreamSettings() {
        globalStreamSettings.reset()
    }

    // MARK: - Tier 2: Per-PC Sparse Overrides

    func perPcSparseSettings(for pcId: String) -> SparseStreamSettings {
        quickSettings.sparseSettings(for: pcId)
    }

    func updatePerPcSparseSettings(for pcId: String, _ mutate: (inout SparseStreamSettings) -> Void) {
        quickSettings.updateSparse(for: pcId, mutate)
    }

    func resetPerPcKnob(_ knob: StreamSettingKnob, for pcId: String) {
        quickSettings.resetKnob(knob, for: pcId)
    }

    // MARK: - Tier 3: Per-Game Sparse Overrides

    func perGameSparseSettings(for pcId: String, appId: String) -> SparseStreamSettings {
        perGameStreamSettings.sparseSettings(for: pcId, appId: appId)
    }

    func hasPerGameOverrides(for pcId: String, appId: String) -> Bool {
        perGameStreamSettings.hasCustomOverrides(for: pcId, appId: appId)
    }

    func customSettingsAppIds(for pcId: String) -> Set<String> {
        perGameStreamSettings.customAppIds(for: pcId)
    }

    func updatePerGameSparseSettings(for pcId: String, appId: String, _ mutate: (inout SparseStreamSettings) -> Void) {
        perGameStreamSettings.updateSparse(for: pcId, appId: appId, mutate)
    }

    func resetPerGameKnob(_ knob: StreamSettingKnob, for pcId: String, appId: String) {
        perGameStreamSettings.resetKnob(knob, for: pcId, appId: appId)
    }

    func resetPerGameSettings(for pcId: String, appId: String) {
        perGameStreamSettings.reset(for: pcId, appId: appId)
    }

    // MARK: - Cascade Resolution (`Global -> Per-PC -> Per-Game -> Live Session`)

    func inheritedStreamSettings(for pcId: String, appId: String?) -> StreamQuickSettings {
        let perPc = quickSettings.sparseSettings(for: pcId)
        if appId != nil {
            return StreamSettingsCascade.resolve(global: globalStreamSettings.settings, perPc: perPc)
        }
        return globalStreamSettings.settings
    }

    func resolvedStreamSettings(
        for pcId: String,
        appId: String? = nil,
        includeLiveSession: Bool = true
    ) -> StreamQuickSettings {
        let perPc = quickSettings.sparseSettings(for: pcId)
        let perGame = appId.map { perGameStreamSettings.sparseSettings(for: pcId, appId: $0) } ?? .empty
        let live = includeLiveSession ? (liveSessionStreamOverrides.state[pcId] ?? .empty) : .empty
        return StreamSettingsCascade.resolve(
            global: globalStreamSettings.settings,
            perPc: perPc,
            perGame: perGame,
            liveSession: live
        )
    }

    func hasActiveLiveSessionOverrides(for pcId: String) -> Bool {
        !(liveSessionStreamOverrides.state[pcId]?.isEmpty ?? true)
    }

    func clearLiveSessionOverrides(for pcId: String) {
        guard liveSessionStreamOverrides.state[pcId] != nil else { return }
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            copy.removeValue(forKey: pcId)
            return copy
        }
    }

    // MARK: - Tier 4: Live Mid-Stream Reconfiguration (`This session` + Promote)

    /// Edits the active stream's transient Tier 4 (`This session`) settings and
    /// dispatches real live mid-stream reconfiguration over Satellite Protocol 7
    /// (`POST /api/screen { keep, quickSettings }`) or Moonlight Fast Path 3
    /// (`/resume` + RTSP `ANNOUNCE`) without silently overwriting saved profiles!
    func updateActivePictureQuickSettings(_ mutate: @escaping (inout StreamQuickSettings) -> Void) {
        guard let pcId = activePictureStreamPcId else { return }
        let appId = activePictureStreamAppId
        let base = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false)
        let previous = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        var next = previous
        mutate(&next)
        guard next != previous else { return }

        let nextLive = SparseStreamSettings.diff(from: base, to: next)
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            if nextLive.isEmpty {
                copy.removeValue(forKey: pcId)
            } else {
                copy[pcId] = nextLive
            }
            return copy
        }
        dispatchLiveStreamReconfigure(from: previous, to: next, pcId: pcId)
    }

    /// Resets transient live session edits back to the inherited profile and
    /// applies the inherited settings live immediately.
    func resetActivePictureQuickSettings() {
        guard let pcId = activePictureStreamPcId else { return }
        let appId = activePictureStreamAppId
        let previous = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        clearLiveSessionOverrides(for: pcId)
        let next = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false)
        dispatchLiveStreamReconfigure(from: previous, to: next, pcId: pcId)
    }

    /// Promotes active transient session overrides into Tier 3 Per-Game settings (`Save for this game`),
    /// re-diffing against `Global + Per-PC` so inherited defaults are never stored redundantly.
    func saveActiveSessionSettingsForCurrentGame() {
        guard let pcId = activePictureStreamPcId,
              let appId = activePictureStreamAppId,
              !appId.isEmpty,
              let live = liveSessionStreamOverrides.state[pcId],
              !live.isEmpty else { return }
        let inherited = inheritedStreamSettings(for: pcId, appId: appId)
        let target = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        let sparse = SparseStreamSettings.diff(from: inherited, to: target)
        perGameStreamSettings.updateSparse(for: pcId, appId: appId) { $0 = sparse }
        clearLiveSessionOverrides(for: pcId)
    }

    /// Promotes active transient session overrides into Tier 2 Per-PC settings (`Save for this PC`),
    /// re-diffing against Tier 1 Global AND clearing conflicting Tier 3 Per-Game overrides for
    /// the promoted knobs so the active stream never snaps back to stale Per-Game values.
    func saveActiveSessionSettingsForCurrentPc() {
        guard let pcId = activePictureStreamPcId,
              let live = liveSessionStreamOverrides.state[pcId],
              !live.isEmpty else { return }
        let global = globalStreamSettings.settings
        let currentPerPc = StreamSettingsCascade.resolve(
            global: global,
            perPc: quickSettings.sparseSettings(for: pcId)
        )
        let promotedTarget = live.applying(onto: currentPerPc)
        let sparsePerPc = SparseStreamSettings.diff(from: global, to: promotedTarget)
        quickSettings.updateSparse(for: pcId) { $0 = sparsePerPc }
        if let appId = activePictureStreamAppId, !appId.isEmpty {
            perGameStreamSettings.updateSparse(for: pcId, appId: appId) { gameSparse in
                for knob in StreamSettingKnob.allCases where live.isCustomized(knob) {
                    gameSparse.resetKnob(knob)
                }
                if live.doubleRefresh != nil {
                    gameSparse.doubleRefresh = nil
                }
                if live.preferredProtocol != nil {
                    gameSparse.preferredProtocol = nil
                }
            }
        }
        clearLiveSessionOverrides(for: pcId)
    }

    internal func dispatchLiveStreamReconfigure(
        from previous: StreamQuickSettings,
        to next: StreamQuickSettings,
        pcId: String
    ) {
        let isSatellite = !ConnectionHub.isMoonlight(pcId)
        let fastPath = StreamReconfigureFastPath.classify(from: previous, to: next, isSatellite: isSatellite)
        if previous.sessionMode != next.sessionMode {
            if let explicitMode = next.sessionMode.sessionInputMode {
                setSessionInputMode(explicitMode, for: pcId)
            } else {
                clearExplicitSessionInputMode(for: pcId)
            }
        }
        guard fastPath != .none else { return }
        if isSatellite {
            Task { [weak self] in
                _ = await self?.screen.applyLiveQuickSettings(
                    next,
                    fastPath: fastPath,
                    on: pcId
                )
            }
        } else {
            network.moonlight.reconfigureLiveVideoStream(hostId: pcId)
        }
    }

    /// Resolves full Moonlight `MoonlightStreamConfig` + virtual display flags
    /// from D-103 3-tier settings + true native display metrics (`D-103`).
    func resolveMoonlightLaunchParameters(
        hostId: String,
        appId: String
    ) -> (config: MoonlightStreamConfig, virtualDisplay: Bool, doubleRefresh: Bool) {
        let resolved = resolvedStreamSettings(for: hostId, appId: appId)
        let display = screen.displayMetrics
        let hostInfo = network.moonlight.hostFacts[hostId]
        let codecSupport = hostInfo?.codecSupport ?? [.h264, .hevc]
        let config = resolved.resolveMoonlightConfig(
            displayWidth: display.widthPx,
            displayHeight: display.heightPx,
            displayMaxFps: display.maxFps,
            displaySupportsHdr10: display.supportsHdr10Display,
            deviceSupportsAv1: ScreenHardwareCaps.supportsHardwareAv1(),
            deviceMaxAudioChannels: ScreenHardwareCaps.maxAudioOutputChannels(),
            hostCodecSupport: codecSupport
        )
        let wantsVirtual = resolved.displayStrategy == .virtual
        return (config: config, virtualDisplay: wantsVirtual, doubleRefresh: resolved.doubleRefresh)
    }

    // MARK: - D-104 Offline Rich Game Library & Authenticated Artwork

    /// Unified library app catalog for either a Satellite PC (merging rich
    /// `GET /api/screen/library` with live `running` state & remembered fallback)
    /// or a Moonlight / Sunshine / Apollo PC (`GET /applist`).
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

    internal func moonlightLibraryApps(for pcId: String) -> [ScreenAppDto] {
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

    private func persistMoonlightAppsIfAvailable(for pcId: String) {
        let apps = network.moonlight.hostApps[pcId] ?? []
        guard !apps.isEmpty, var record = network.moonlight.store.host(id: pcId) else { return }
        let mapped = apps.map { RememberedMoonlightApp(id: $0.id, title: $0.title, hdrSupported: $0.hdrSupported) }
        if record.cachedApps != mapped {
            record.cachedApps = mapped
            network.moonlight.store.put(record)
        }
    }

    /// Authenticated LAN artwork fetch routing TOFU+HMAC+`If-None-Match` on
    /// Satellite (`GET /api/screen/apps/{id}/art?kind=`) and mTLS binary
    /// `/appasset` on Moonlight / Sunshine / Apollo / Wolf (`D-104`).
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
}
