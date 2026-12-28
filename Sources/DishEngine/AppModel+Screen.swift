// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import DishCore
import Foundation

/// Wires Protocol 6 screen & sound sessions, facts, intents, D-96 video-player
/// command overlay & live telemetry HUD, auto-binding of connected unbound
/// physical controllers on Play, display metrics, and latest decoded frames.
package extension AppModel {

    internal func wireScreen() {
        let wifi = network.wifi
        wifi.onScreenGrantChanged = { [weak self] pcId, granted, reason in
            self?.screen.handleGrantChanged(pcId: pcId, granted: granted, denyReason: reason)
        }
        wifi.onScreenEpochNoticed = { [weak self] pcId, epoch in
            self?.screen.handleEpochNoticed(pcId: pcId, epoch: epoch)
        }
        wifi.onConnectionDropped = { [weak self] pcId in
            self?.screen.handleConnectionDropped(pcId: pcId)
        }
        screen.isSceneActive = { [weak self] in
            self?.isSceneActive ?? false
        }
        screen.currentLinkKind = { [weak self] in
            self?.reachability.linkKind ?? .wifi
        }
        screen.quickSettingsForPc = { [weak self] pcId in
            self?.resolvedStreamSettings(for: pcId, appId: nil) ?? .defaults
        }
        screen.resolvedSettingsForStream = { [weak self] pcId, appId in
            self?.resolvedStreamSettings(for: pcId, appId: appId) ?? .defaults
        }
        screen.onPictureSessionEnded = { [weak self] pcId in
            self?.clearLiveSessionOverrides(for: pcId)
        }
        screen.autoBindUnboundControllers = { [weak self] pcId in
            self?.autoBindPhysicalControllersIfUnbound(to: pcId) ?? []
        }
        screen.undoAutoBoundControllers = { [weak self] slotIds in
            for slotId in slotIds {
                self?.unbind(slotId: slotId)
            }
        }
    }

    // MARK: - Narrow Observable Facts

    /// True while a moving live picture holds the display awake (10-min still lapse).
    var pictureHoldingScreenAwake: Bool {
        screen.pictureHoldingScreenAwake || network.moonlight.activeVideoHostId != nil
    }

    /// Pending one-shot screen/sound UI event observed by `ShellObserversLayer`.
    var pendingScreenEvent: ScreenEventEnvelope? {
        screen.pendingUiEvent
    }

    /// Isolated 2 Hz telemetry readout observed exclusively by leaf HUD /
    /// Picture figures views so `PlayCover` and 120 Hz touch layers stay calm.
    func livePictureTelemetry(for pcId: String) -> ScreenStreamStats {
        if network.moonlight.activeVideoHostId == pcId {
            return network.moonlight.liveVideoStats()
        }
        return screen.telemetry.stats(for: pcId)
    }

    /// Narrow slice for Home Play cards, PC detail `Screen and sound`, and PlayCover.
    /// Does NOT observe 2 Hz `screen.telemetry` ticks!
    var screenPlayFacts: ScreenPlayFacts {
        let now = clockNow
        let pcs = network.hub.connectionsWithoutLatency
            .filter { $0.kind == .satellite }
            .map { buildPcScreenFact(for: $0, now: now) }
        let moonlightApps = buildMoonlightAppsByPc()
        if let mlHostId = network.moonlight.activeVideoHostId {
            return buildMoonlightActiveScreenPlayFacts(pcs: pcs, moonlightAppsByPc: moonlightApps, hostId: mlHostId)
        }
        let activePcId = screen.activePicturePcId
        let activeFact = activePcId.flatMap { id in pcs.first { $0.id == id } }
        let activeAppId = activeFact?.state?.app?.id
        let activeApp = activeAppId.flatMap { id in activeFact?.state?.apps.first { $0.id == id } }
        let onScreenBound = activePcId != nil && network.hub.bindings[onScreenSlotId] == activePcId
        let activeIsDesktop = activeApp?.kind == "desktop" || activeAppId == ScreenDecisions.desktopAppId
        let activeInputMode: SessionInputMode = activePcId.flatMap { sessionInputModes.state[$0] }
            ?? activeFact?.state?.sessionMode
            ?? (activeIsDesktop ? .desktop : .game)
        let activeQuick = activePcId.map { resolvedStreamSettings(for: $0, appId: activeAppId) } ?? .defaults
        let hasLiveOverrides = activePcId.map(hasActiveLiveSessionOverrides) ?? false
        return ScreenPlayFacts(
            pcs: pcs,
            activePicturePcId: activePcId,
            activePicturePcName: activeFact?.pcName,
            pictureStats: activeFact?.stats ?? ScreenStreamStats(),
            pictureOverlayVisible: screen.pictureOverlayVisible,
            pictureTelemetryHudEnabled: streaming.state.playTelemetryHudEnabled,
            pictureTelemetryHudMode: streaming.state.telemetryHudMode,
            pictureAppId: activeAppId,
            pictureAppName: activeApp?.name,
            pictureAppIsDesktop: activeIsDesktop,
            pictureStillRunningAppId: activeFact?.stillRunningAppId,
            pictureStillRunningAppName: activeFact?.stillRunningAppName,
            pictureSoundHere: activeFact?.hasSoundHere ?? false,
            pictureSoundSupported: activeFact?.soundSupported ?? false,
            pictureAudioState: activeFact?.telemetryAudioState ?? .soundOff,
            pictureStatus: screen.currentPictureStatus(),
            displayMaxFps: screen.displayMetrics.maxFps,
            onScreenBoundToPicturePc: onScreenBound,
            pictureSessionInputMode: activeInputMode,
            pictureDesktopTouchStyle: desktopTouchStyleSource.state,
            pictureApps: (activeFact?.state?.apps ?? []).filter { !$0.hidden },
            pictureQuickSettings: activeQuick,
            pictureHasLiveSessionOverrides: hasLiveOverrides,
            pictureDiagnosticFix: activeFact.flatMap { activeStreamDiagnosticFix(for: $0) },
            displayMetrics: screen.displayMetrics,
            pictureCapabilityGate: activePcId.map { streamCapabilityGate(for: $0) },
            moonlightAppsByPc: moonlightApps
        )
    }

    private func buildMoonlightAppsByPc() -> [String: [ScreenAppDto]] {
        var out: [String: [ScreenAppDto]] = [:]
        for row in network.hub.connectionsWithoutLatency where row.kind == .moonlight {
            let apps = moonlightLibraryApps(for: row.id)
            if !apps.isEmpty {
                out[row.id] = apps
            }
        }
        return out
    }

    private func buildMoonlightActiveScreenPlayFacts(
        pcs: [PcScreenFact],
        moonlightAppsByPc: [String: [ScreenAppDto]],
        hostId: String
    ) -> ScreenPlayFacts {
        let hostName = network.moonlight.hostFor(hostId)?.name ?? hostId
        let appId = network.moonlight.activeVideoAppId
        let appName = network.moonlight.activeVideoAppName
        let apps = moonlightAppsByPc[hostId] ?? moonlightLibraryApps(for: hostId)
        let activeQuick = resolvedStreamSettings(for: hostId, appId: appId)
        let isDesktop = (appName ?? "").localizedCaseInsensitiveContains("desktop")
        let inputMode = sessionInputModes.state[hostId] ?? (isDesktop ? .desktop : .game)
        let status: PicturePillStatus? = network.moonlight.isSwitchingVideoStream ? .switching : nil
        return ScreenPlayFacts(
            pcs: pcs,
            activePicturePcId: hostId,
            activePicturePcName: hostName,
            pictureStats: network.moonlight.liveVideoStats(),
            pictureOverlayVisible: screen.pictureOverlayVisible,
            pictureTelemetryHudEnabled: streaming.state.playTelemetryHudEnabled,
            pictureTelemetryHudMode: streaming.state.telemetryHudMode,
            pictureAppId: appId,
            pictureAppName: appName,
            pictureAppIsDesktop: isDesktop,
            pictureSoundHere: true,
            pictureSoundSupported: true,
            pictureAudioState: .soundOn,
            pictureStatus: status,
            displayMaxFps: screen.displayMetrics.maxFps,
            onScreenBoundToPicturePc: network.hub.bindings[onScreenSlotId] == hostId,
            pictureSessionInputMode: inputMode,
            pictureDesktopTouchStyle: desktopTouchStyleSource.state,
            pictureApps: apps,
            pictureQuickSettings: activeQuick,
            pictureHasLiveSessionOverrides: hasActiveLiveSessionOverrides(for: hostId),
            pictureDiagnosticFix: nil,
            displayMetrics: screen.displayMetrics,
            pictureCapabilityGate: streamCapabilityGate(for: hostId),
            moonlightAppsByPc: moonlightAppsByPc
        )
    }

    private func buildPcScreenFact(for row: ConnectionSummary, now: Date) -> PcScreenFact {
        let conn = network.wifi.get(row.id)
        let snap = screen.snapshot(for: row.id)
        let grants = network.wifi.screenGrants
        let coarseStats = ScreenStreamStats(
            stalled: snap.stalled,
            videoBlocked: snap.videoBlocked,
            hasPicture: snap.hasPicture
        )
        return PcScreenFact(
            id: row.id,
            pcName: row.name,
            linkState: row.live,
            notice: attemptNotice(attemptNotices.state[row.id], live: row.live),
            protocolCompat: row.compat,
            showsPlayCard: grants.showsPlayCard(for: row.id),
            screenCapabilityPresent: conn?.hostScreenPresent ?? false,
            screenSupported: conn?.hostScreenSupported ?? false,
            soundSupported: conn?.hostSoundSupported ?? false,
            hostScreenCapabilities: conn?.hostScreenCapabilities ?? ServerHostScreenCapabilities(),
            hostSoundCapabilities: conn?.hostSoundCapabilities ?? ServerHostSoundCapabilities(),
            screenGranted: conn?.screenGranted ?? false,
            screenDenyReason: conn?.screenDenyReason,
            rememberedApps: grants.rememberedApps(for: row.id),
            libraryApps: snap.libraryApps,
            scanningLibrary: snap.scanningLibrary,
            state: snap.state,
            stats: coarseStats,
            targets: snap.targets,
            pendingAppId: snap.pendingAppId,
            closingAppIds: snap.closingAppIds,
            stillRunningNotice: snap.stillRunningAppId != nil || (snap.stillRunningNoticeUntil.map { $0 > now } ?? false),
            stillRunningAppId: snap.stillRunningAppId,
            stillRunningAppName: snap.stillRunningAppName,
            soundErrorNotice: snap.soundErrorNoticeUntil.map { $0 > now } ?? false,
            soundOffNotice: snap.soundOffNoticeUntil.map { $0 > now } ?? false,
            pictureFailedNotice: snap.pictureFailedNotice
        )
    }

    // MARK: - Intents

    /// Direct lock-free frame & cursor source for `PictureSurfaceView`'s RT
    /// Metal render thread (eliminates 120 Hz `@MainActor` polling).
    func activePictureFrameSource() -> PictureFrameSource? {
        if let mlSource = network.moonlight.activeVideoFrameSource {
            return mlSource
        }
        return screen.activePictureFrameSource
    }

    /// Consumes the latest VideoToolbox `CMVideoFormatDescription` for tvOS
    /// `AVDisplayCriteria` refresh-rate & HDR10 switching.
    func takeActiveVideoFormatDescription() -> CMVideoFormatDescription? {
        activeVideoFormatDescription()
    }

    /// Returns the newest VideoToolbox `CMVideoFormatDescription` for `pcId`
    /// (retained until teardown so tvOS `TVDisplayModeController` stays idempotent).
    func activeVideoFormatDescription(for pcId: String? = nil) -> CMVideoFormatDescription? {
        if network.moonlight.activeVideoHostId != nil, pcId == nil || pcId == network.moonlight.activeVideoHostId {
            return network.moonlight.activeVideoFormatDescription()
        }
        return screen.activeVideoFormatDescription(for: pcId)
    }

    /// Target video refresh rate (Hz) and HDR10 state of the active picture stream
    /// for tvOS `AVDisplayCriteria` matching.
    func activePictureDisplaySignal(for pcId: String? = nil) -> (refreshHz: Int, isHdr10: Bool)? {
        if let mlHostId = network.moonlight.activeVideoHostId, pcId == nil || pcId == mlHostId {
            return network.moonlight.activeVideoDisplaySignal()
        }
        guard let targetId = pcId ?? screen.activePicturePcId else { return nil }
        let snap = screen.snapshot(for: targetId)
        let stats = screen.telemetry.rawStats(for: targetId)
        let video = snap.state?.stream?.video
        let hz = video?.virtualRefreshHz ?? video?.fps ?? stats.fps
        let resolvedHz = hz > 0 ? hz : screen.displayMetrics.maxFps
        let isHdr10 = (video?.isHdr10 ?? false) || stats.hdr10
        return (refreshHz: resolvedHz, isHdr10: isHdr10)
    }

    func takeLatestPictureFrame() -> CVPixelBuffer? {
        screen.takeLatestPictureFrame()
    }

    func takeLatestPictureFrameWithHdr() -> (buffer: CVPixelBuffer, isHdr10: Bool)? {
        screen.takeLatestPictureFrameWithHdr()
    }

    /// Lock-free 14-field D-95 per-stage telemetry snapshot for the active PC.
    func screenTelemetrySnapshot(for pcId: String? = nil) -> ScreenTelemetrySnapshot {
        screen.telemetrySnapshot(for: pcId)
    }

    func updateDisplayMetrics(_ metrics: ScreenDisplayMetrics) {
        screen.updateDisplayMetrics(metrics)
    }

    func updateNowPlayingTitle(_ title: String) {
        screen.updateNowPlayingTitle(title)
    }

    func updateAcceptLanguage(_ language: String?) {
        screen.updateAcceptLanguage(language)
    }

    func consumeScreenEvent(_ id: UUID) {
        screen.consumeUiEvent(id)
    }

    func pressPlayAppTile(appId: String, on pcId: String, cardStaysInView: Bool) {
        if ConnectionHub.isMoonlight(pcId) {
            network.moonlight.startVideoStream(hostId: pcId, appId: appId)
            return
        }
        Task { [weak self] in
            await self?.screen.pressAppTile(appId: appId, on: pcId, cardStaysInView: cardStaysInView)
        }
    }

    func showScreenHere(on pcId: String) {
        Task { [weak self] in
            await self?.screen.showHere(on: pcId)
        }
    }

    func setScreenVideoTarget(_ target: String, on pcId: String) {
        Task { [weak self] in
            await self?.screen.setVideoTarget(target, on: pcId)
        }
    }

    func setScreenSoundHere(_ enabled: Bool, on pcId: String) {
        Task { [weak self] in
            await self?.screen.setSoundHere(enabled, on: pcId)
        }
    }

    func setScreenSoundOff(on pcId: String) {
        Task { [weak self] in
            await self?.screen.setSoundOff(on: pcId)
        }
    }

    func setScreenSoundWithPicture(on pcId: String) {
        Task { [weak self] in
            await self?.screen.setSoundWithPicture(on: pcId)
        }
    }

    func togglePicturePlaySound() {
        guard let pcId = screen.activePicturePcId else { return }
        screen.notePictureOverlayInteraction()
        let audioHere = screen.snapshot(for: pcId).state?.audio.location == .selfDevice
        if audioHere {
            setScreenSoundOff(on: pcId)
        } else {
            setScreenSoundWithPicture(on: pcId)
        }
    }

    func togglePictureTelemetryHud() {
        cyclePictureTelemetryHudMode()
    }

    func closeActivePictureApp(_ appId: String) {
        guard let pcId = activePictureStreamPcId else { return }
        screen.dismissPictureOverlay()
        closeScreenApp(appId, on: pcId)
    }

    func forceCloseActivePictureApp(_ appId: String) {
        guard let pcId = activePictureStreamPcId else { return }
        screen.dismissPictureOverlay()
        if ConnectionHub.isMoonlight(pcId) {
            closeScreenApp(appId, on: pcId)
            return
        }
        forceCloseScreenApp(appId, on: pcId)
    }

    func dismissActiveStillRunningNotice() {
        guard let pcId = screen.activePicturePcId else { return }
        screen.dismissStillRunningNotice(on: pcId)
    }

    /// Unified leave action for `PlayCover`: stops an active picture (leaving
    /// the app running on the PC) or stops the on-screen controller.
    func leavePlayCover() {
        pads.source.processor.setGamepadForwardingSuppressed(false)
        hardwareInput.targetBox.store(nil)
        desktopTargetsByPc.removeAll()
        if let mlHostId = network.moonlight.activeVideoHostId {
            clearLiveSessionOverrides(for: mlHostId)
            network.moonlight.stopVideoStream(hostId: mlHostId)
            return
        }
        if screen.activePicturePcId != nil {
            closePicturePlay()
        } else {
            stopOnScreenGamepad()
        }
    }

    /// Resolves human-readable controller names for auto-bound slot IDs.
    func controllerNames(for slotIds: [String]) -> [String] {
        let byId = Dictionary(uniqueKeysWithValues: controllersFacts.controllers.map { ($0.id, $0.name) })
        return slotIds.map { byId[$0] ?? $0 }
    }

    func stopScreenStreaming(on pcId: String) {
        if ConnectionHub.isMoonlight(pcId) {
            clearLiveSessionOverrides(for: pcId)
            network.moonlight.stopVideoStream(hostId: pcId)
            return
        }
        Task { [weak self] in
            await self?.screen.stopStreaming(on: pcId)
        }
    }

    func closeScreenApp(_ appId: String, on pcId: String) {
        if ConnectionHub.isMoonlight(pcId) {
            clearLiveSessionOverrides(for: pcId)
            if let host = network.moonlight.hostFor(pcId) {
                network.moonlight.quitHostApp(host)
            }
            return
        }
        Task { [weak self] in
            await self?.screen.closeApp(appId, on: pcId)
        }
    }

    func forceCloseScreenApp(_ appId: String, on pcId: String) {
        Task { [weak self] in
            await self?.screen.forceCloseApp(appId, on: pcId)
        }
    }

    func closePicturePlay() {
        guard let pcId = screen.activePicturePcId else { return }
        Task { [weak self] in
            await self?.screen.closePictureSurface(on: pcId)
        }
    }

    func startScreenTargetsPolling(for pcId: String) {
        screen.startTargetPolling(for: pcId)
    }

    func stopScreenTargetsPolling(for pcId: String) {
        screen.cancelTargetPolling(for: pcId)
    }

    func clearPendingPlayTiles() {
        screen.clearAllPendingTiles()
    }

    func togglePictureOverlay() {
        screen.togglePictureOverlay()
    }

    func summonPictureOverlay() {
        screen.summonPictureOverlay()
    }

    func dismissPictureOverlay() {
        screen.dismissPictureOverlay()
    }

    func notePictureOverlayInteraction() {
        screen.notePictureOverlayInteraction()
    }

    func notePictureSurfaceTouched() {
        screen.notePictureSurfaceTouched()
    }

    func setPictureOverlayPaused(_ paused: Bool) {
        screen.setPictureOverlayPaused(paused)
    }

    func setPicturePillMenuOpen(_ open: Bool) {
        screen.setPicturePillMenuOpen(open)
    }

    func setPictureVoiceOverActive(_ active: Bool) {
        screen.setPictureVoiceOverActive(active)
    }

    func undoAutoBoundControllers(_ slotIds: [String]) {
        screen.undoAutoBoundControllers(slotIds)
    }

    /// Preferred default PlayScreen when opening a live picture: Gamepad if
    /// on-screen controller is bound to that PC, otherwise picture alone (`No controls`).
    func defaultPlayScreenForPicture(on pcId: String) -> PlayScreen {
        network.hub.bindings[onScreenSlotId] == pcId ? .gamepad : .picture
    }

    private func autoBindPhysicalControllersIfUnbound(to pcId: String) -> [String] {
        var newlyBound: [String] = []
        for slot in pads.slots where network.hub.bindings[slot.id] == nil {
            bind(slotId: slot.id, to: pcId)
            if network.hub.bindings[slot.id] == pcId {
                newlyBound.append(slot.id)
            }
        }
        return newlyBound
    }
}
