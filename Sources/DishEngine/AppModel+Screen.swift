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
        (screen.hostBridge as? AppModelScreenHostBridge)?.owner = self
        playOverlay.bindActivePicture { [weak self] in
            self?.activePictureStreamPcId != nil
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

    /// Narrow slice #0 (`IOS-B3`): coarse boolean preventing root `TVShellView`
    /// invalidation on minute ticks, overlay toggles, or per-PC snapshot updates.
    var hasActivePictureStream: Bool {
        screen.activePicturePcId != nil || network.moonlight.activeVideoHostId != nil
    }

    /// Narrow slice #1 (`IOS-B3`): Home Play cards & Top Shelf snapshot with
    /// zero dependency on `clockNow` or `PlayOverlayController`.
    var homePlayCardsFacts: HomePlayCardsFacts {
        let pcs = network.hub.connectionsWithoutLatency.compactMap { row -> PcScreenFact? in
            switch row.kind {
            case .satellite: buildPcScreenFact(for: row)
            case .moonlight: buildMoonlightPcScreenFact(for: row)
            case .bluetooth: nil
            }
        }
        return HomePlayCardsFacts(pcs: pcs, moonlightAppsByPc: buildMoonlightAppsByPc())
    }

    /// Narrow slice #2 (`IOS-B3`): active picture stream metadata without overlay stack churn.
    var activePictureFacts: ActivePictureFacts {
        ActivePictureFacts(from: screenPlayFacts)
    }

    /// Narrow slice #3 (`IOS-B3`): Play command overlay stack, banners, and sheets.
    var playOverlayFacts: PlayOverlayFacts {
        PlayOverlayFacts(from: screenPlayFacts)
    }

    /// Composite Play slice (zero `clockNow` dependency; transient 3 s banners
    /// clear via `ScreenAppCloseAndWatchCoordinator`'s dedicated banner timer).
    var screenPlayFacts: ScreenPlayFacts {
        let cards = homePlayCardsFacts
        if let mlHostId = network.moonlight.activeVideoHostId {
            return buildMoonlightActiveScreenPlayFacts(pcs: cards.pcs, moonlightAppsByPc: cards.moonlightAppsByPc, hostId: mlHostId)
        }
        return buildSatelliteScreenPlayFacts(pcs: cards.pcs, moonlightAppsByPc: cards.moonlightAppsByPc)
    }

    private func buildSatelliteScreenPlayFacts(
        pcs: [PcScreenFact],
        moonlightAppsByPc: [String: [ScreenAppDto]]
    ) -> ScreenPlayFacts {
        let activePcId = screen.activePicturePcId
        let activeFact = activePcId.flatMap { id in pcs.first { $0.id == id } }
        let activeAppId = activeFact?.state?.app?.id
        let activeApp = activeAppId.flatMap { id in activeFact?.state?.apps.first { $0.id == id } }
        let activeIsDesktop = activeApp?.kind == "desktop" || activeAppId == ScreenDecisions.desktopAppId
        let audioFacts = activePcId.map { buildSatelliteAudioStreamFacts(for: $0, fact: activeFact) } ?? AudioStreamFacts()
        return ScreenPlayFacts(
            pcs: pcs,
            activePicturePcId: activePcId,
            activePicturePcName: activeFact?.pcName,
            pictureStats: activeFact?.stats ?? ScreenStreamStats(),
            pictureOverlayVisible: playOverlay.isOverlayVisible,
            picturePlayOverlayStack: playOverlay.stack,
            pictureTelemetryHudEnabled: streaming.state.playTelemetryHudEnabled,
            pictureTelemetryHudMode: streaming.state.telemetryHudMode,
            pictureAppId: activeAppId,
            pictureAppName: activeApp?.name,
            pictureAppIsDesktop: activeIsDesktop,
            pictureStillRunningAppId: activeFact?.stillRunningAppId,
            pictureStillRunningAppName: activeFact?.stillRunningAppName,
            pictureSoundHere: (activeFact?.hasSoundHere ?? false) && !audioFacts.locallyMuted,
            pictureSoundSupported: activeFact?.soundSupported ?? false,
            pictureAudioState: audioFacts.locallyMuted ? .soundOff : (activeFact?.telemetryAudioState ?? .soundOff),
            pictureStatus: screen.currentPictureStatus(),
            displayMaxFps: screen.displayMetrics.maxFps,
            onScreenBoundToPicturePc: activePcId != nil && network.hub.bindings[onScreenSlotId] == activePcId,
            pictureSessionInputMode: resolveSatelliteInputMode(pcId: activePcId, fact: activeFact, isDesktop: activeIsDesktop),
            pictureDesktopTouchStyle: desktopTouchStyleSource.state,
            pictureApps: (activeFact?.state?.apps ?? []).filter { !$0.hidden },
            pictureQuickSettings: activePcId.map { resolvedStreamSettings(for: $0, appId: activeAppId) } ?? .defaults,
            pictureHasLiveSessionOverrides: activePcId.map(hasActiveLiveSessionOverrides) ?? false,
            pictureHasLiveVideoOverrides: activePcId.map(hasActiveLiveVideoOverrides) ?? false,
            pictureHasLiveAudioOverrides: activePcId.map(hasActiveLiveAudioOverrides) ?? false,
            pictureDiagnosticFix: activeFact.flatMap { activeStreamDiagnosticFix(for: $0) },
            displayMetrics: screen.displayMetrics,
            pictureCapabilityGate: activePcId.map { streamCapabilityGate(for: $0) },
            moonlightAppsByPc: moonlightAppsByPc,
            pictureAudioStreamFacts: audioFacts,
            pictureMultiStreamFacts: buildMultiStreamFacts(from: activeFact),
            pictureIsSatellite: true
        )
    }

    private func resolveSatelliteInputMode(pcId: String?, fact: PcScreenFact?, isDesktop: Bool) -> SessionInputMode {
        pcId.flatMap { sessionInputModes.state[$0] } ?? fact?.state?.sessionMode ?? (isDesktop ? .desktop : .game)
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
        let isDesktop = (appName ?? "").localizedCaseInsensitiveContains("desktop")
        let locallyMuted = isLocalAudioMuted(for: hostId)
        return ScreenPlayFacts(
            pcs: pcs,
            activePicturePcId: hostId,
            activePicturePcName: hostName,
            pictureStats: network.moonlight.liveVideoStats(),
            pictureOverlayVisible: playOverlay.isOverlayVisible,
            picturePlayOverlayStack: playOverlay.stack,
            pictureTelemetryHudEnabled: streaming.state.playTelemetryHudEnabled,
            pictureTelemetryHudMode: streaming.state.telemetryHudMode,
            pictureAppId: appId,
            pictureAppName: appName,
            pictureAppIsDesktop: isDesktop,
            pictureSoundHere: !locallyMuted,
            pictureSoundSupported: true,
            pictureAudioState: locallyMuted ? .soundOff : .soundOn,
            pictureStatus: network.moonlight.isSwitchingVideoStream ? .switching : nil,
            displayMaxFps: screen.displayMetrics.maxFps,
            onScreenBoundToPicturePc: network.hub.bindings[onScreenSlotId] == hostId,
            pictureSessionInputMode: sessionInputModes.state[hostId] ?? (isDesktop ? .desktop : .game),
            pictureDesktopTouchStyle: desktopTouchStyleSource.state,
            pictureApps: moonlightAppsByPc[hostId] ?? moonlightLibraryApps(for: hostId),
            pictureQuickSettings: resolvedStreamSettings(for: hostId, appId: appId),
            pictureHasLiveSessionOverrides: hasActiveLiveSessionOverrides(for: hostId),
            pictureHasLiveVideoOverrides: hasActiveLiveVideoOverrides(for: hostId),
            pictureHasLiveAudioOverrides: hasActiveLiveAudioOverrides(for: hostId),
            pictureDiagnosticFix: nil,
            displayMetrics: screen.displayMetrics,
            pictureCapabilityGate: streamCapabilityGate(for: hostId),
            moonlightAppsByPc: moonlightAppsByPc,
            pictureAudioStreamFacts: buildMoonlightAudioFacts(hostId: hostId, locallyMuted: locallyMuted),
            pictureIsSatellite: false
        )
    }

    private func buildMoonlightAudioFacts(hostId: String, locallyMuted: Bool) -> AudioStreamFacts {
        AudioStreamFacts(
            pcId: hostId,
            hostSupportsSound: true,
            audioOn: .selfDevice,
            audioRoute: .picture,
            receivingSound: true,
            locallyMuted: locallyMuted,
            channels: network.moonlight.activeVideoConfig?.audioChannels ?? 2,
            isMoonlight: true
        )
    }

    private func buildPcScreenFact(for row: ConnectionSummary) -> PcScreenFact {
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
            isSatellite: true,
            speaksProtocol8: network.wifi.speaksProtocol8(for: row.id),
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
            preferredDestinationTarget: screen.preferredDestinationByPc[row.id],
            castOverlayMode: screen.castOverlayModeByPc[row.id] ?? .intro,
            pendingAppId: snap.pendingAppId,
            closingAppIds: snap.closingAppIds,
            stillRunningNotice: snap.stillRunningAppId != nil || snap.stillRunningNoticeUntil != nil,
            stillRunningAppId: snap.stillRunningAppId,
            stillRunningAppName: snap.stillRunningAppName,
            soundErrorNotice: snap.soundErrorNoticeUntil != nil,
            soundOffNotice: snap.soundOffNoticeUntil != nil,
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
        if network.moonlight.activeVideoHostId != nil {
            return network.moonlight.activeMediaReceiver?.frameMailbox.takeLatestFrame()
        }
        return screen.takeLatestPictureFrameWithHdr()
    }

    /// Lock-free 14-field D-95 per-stage telemetry snapshot for the active PC (Satellite or Moonlight).
    func screenTelemetrySnapshot(for pcId: String? = nil) -> ScreenTelemetrySnapshot {
        let targetId = pcId ?? activePictureStreamPcId
        if let targetId, targetId == network.moonlight.activeVideoHostId {
            return network.moonlight.activeVideoTelemetrySnapshot()
        }
        return screen.telemetrySnapshot(for: targetId)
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
        if ConnectionHub.isMoonlight(pcId) {
            let apps = network.moonlight.hostApps[pcId] ?? []
            let targetAppId = network.moonlight.activeVideoAppId
                ?? apps.first(where: { $0.title.localizedCaseInsensitiveContains("desktop") })?.id
                ?? apps.first?.id
            if let targetAppId {
                network.moonlight.startVideoStream(hostId: pcId, appId: targetAppId)
            }
            return
        }
        Task { [weak self] in
            await self?.screen.showHere(on: pcId)
        }
    }

    func togglePictureTelemetryHud() {
        cyclePictureTelemetryHudMode()
    }

    func closeActivePictureApp(_ appId: String) {
        guard let pcId = activePictureStreamPcId else { return }
        playOverlay.dismiss()
        closeScreenApp(appId, on: pcId)
    }

    func forceCloseActivePictureApp(_ appId: String) {
        guard let pcId = activePictureStreamPcId else { return }
        playOverlay.dismiss()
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
        desktopVirtualMouse.stop()
        pads.source.processor.setPlayChordHandlers(onOverlayChord: nil, onModeToggleChord: nil)
        tvOverlayOrShellFocused = true
        _ = reconcileInputOwnership(tvOverlayOrShellFocused: true)
        hardwareInput.targetBox.store(nil)
        desktopTargetsByPc.removeAll()
        if let mlHostId = network.moonlight.activeVideoHostId {
            clearLiveSessionOverrides(for: mlHostId)
            clearSessionControlModes(for: mlHostId)
            playOverlay.resetForSessionEnd()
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

    func clearPendingPlayTiles() {
        screen.clearAllPendingTiles()
    }

    func togglePictureOverlay() {
        playOverlay.toggle()
    }

    func summonPictureOverlay(initialFocus: PlayOverlayControlID? = nil) {
        playOverlay.summon(initialFocus: initialFocus)
    }

    func dismissPictureOverlay() {
        playOverlay.dismiss()
    }

    func openPlayOverlaySubmenu(_ submenu: PlayOverlaySubmenu, from opener: PlayOverlayControlID?) {
        playOverlay.openSubmenu(submenu, from: opener)
    }

    func openPlayOverlayConfirmation(_ confirmation: PlayOverlayConfirmation) {
        playOverlay.openConfirmation(confirmation)
    }

    func handlePlayOverlayBack(summonWhenEmpty: Bool = false) {
        playOverlay.popBack(summonWhenEmpty: summonWhenEmpty)
    }

    func setPlayOverlayHold(_ hold: OverlayAutoHideHold, active: Bool) {
        playOverlay.setHold(hold, active: active)
    }

    func notePictureOverlayInteraction() {
        playOverlay.noteInteraction()
    }

    func notePictureSurfaceTouched() {
        playOverlay.toggle()
    }

    func setPictureOverlayPaused(_ paused: Bool) {
        playOverlay.setOverlayPaused(paused)
    }

    func setPicturePillMenuOpen(_ open: Bool) {
        playOverlay.setOverlayPaused(open)
    }

    func setPictureVoiceOverActive(_ active: Bool) {
        playOverlay.setVoiceOverActive(active)
    }

    func undoAutoBoundControllers(_ slotIds: [String]) {
        for slotId in slotIds {
            unbind(slotId: slotId)
        }
    }

    /// Preferred default PlayScreen when opening a live picture: Gamepad if
    /// on-screen controller is bound to that PC, otherwise picture alone (`No controls`).
    func defaultPlayScreenForPicture(on pcId: String) -> PlayScreen {
        network.hub.bindings[onScreenSlotId] == pcId ? .gamepad : .picture
    }

    internal func autoBindPhysicalControllersIfUnbound(to pcId: String) -> [String] {
        let remainingSlots: Int = if let pc = pairedFacts.first(where: { $0.id == pcId }) {
            max(0, pc.maxControllers - (pc.boundControllerIds.count + pc.otherSlots))
        } else {
            4
        }
        guard remainingSlots > 0 else { return [] }
        var newlyBound: [String] = []
        for slot in pads.slots where slot.readable && network.hub.bindings[slot.id] == nil {
            guard newlyBound.count < remainingSlots else { break }
            bind(slotId: slot.id, to: pcId)
            if network.hub.bindings[slot.id] == pcId {
                newlyBound.append(slot.id)
            }
        }
        return newlyBound
    }
}
