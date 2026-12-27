// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import Foundation

/// Wires Protocol 6 screen & sound sessions, facts, intents, auto-binding of
/// connected unbound physical controllers on Play, display metrics, and latest
/// decoded frames onto `AppModel`.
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
        screen.pictureHoldingScreenAwake
    }

    /// Pending one-shot screen/sound UI event observed by `ShellObserversLayer`.
    var pendingScreenEvent: ScreenEventEnvelope? {
        screen.pendingUiEvent
    }

    /// Narrow slice for Home Play cards, PC detail `Screen and sound`, and PlayCover.
    var screenPlayFacts: ScreenPlayFacts {
        let now = clockNow
        let pcs = network.hub.connectionsWithoutLatency
            .filter { $0.kind == .satellite }
            .map { buildPcScreenFact(for: $0, now: now) }
        let activePcId = screen.activePicturePcId
        let activeFact = activePcId.flatMap { id in pcs.first { $0.id == id } }
        let activeAppId = activeFact?.state?.app?.id
        let activeApp = activeAppId.flatMap { id in activeFact?.state?.apps.first { $0.id == id } }
        let onScreenBound = activePcId != nil && network.hub.bindings[onScreenSlotId] == activePcId
        return ScreenPlayFacts(
            pcs: pcs,
            activePicturePcId: activePcId,
            activePicturePcName: activeFact?.pcName,
            pictureStats: activeFact?.stats ?? ScreenStreamStats(),
            picturePillHidden: screen.picturePillHidden,
            pictureAppId: activeAppId,
            pictureAppName: activeApp?.name,
            pictureAppIsDesktop: activeApp?.kind == "desktop" || activeAppId == ScreenDecisions.desktopAppId,
            pictureSoundHere: activeFact?.hasSoundHere ?? false,
            pictureSoundSupported: activeFact?.soundSupported ?? false,
            pictureStatus: screen.currentPictureStatus(),
            displayMaxFps: screen.displayMetrics.maxFps,
            onScreenBoundToPicturePc: onScreenBound
        )
    }

    private func buildPcScreenFact(for row: ConnectionSummary, now: Date) -> PcScreenFact {
        let conn = network.wifi.get(row.id)
        let snap = screen.snapshot(for: row.id)
        let grants = network.wifi.screenGrants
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
            state: snap.state,
            stats: snap.stats,
            targets: snap.targets,
            pendingAppId: snap.pendingAppId,
            closingAppIds: snap.closingAppIds,
            stillRunningNotice: snap.stillRunningNoticeUntil.map { $0 > now } ?? false,
            soundErrorNotice: snap.soundErrorNoticeUntil.map { $0 > now } ?? false,
            soundOffNotice: snap.soundOffNoticeUntil.map { $0 > now } ?? false,
            pictureFailedNotice: snap.pictureFailedNotice
        )
    }

    // MARK: - Intents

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
        let audioHere = screen.snapshot(for: pcId).state?.audio.location == .selfDevice
        if audioHere {
            setScreenSoundOff(on: pcId)
        } else {
            setScreenSoundWithPicture(on: pcId)
        }
    }

    func closeActivePictureApp(_ appId: String) {
        guard let pcId = screen.activePicturePcId else { return }
        closeScreenApp(appId, on: pcId)
    }

    /// Unified Back action for `PlayCover`: stops an active picture (and its
    /// attached sound) when showing a PC's screen, otherwise stops the on-screen pad.
    func leavePlayCover() {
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
        Task { [weak self] in
            await self?.screen.stopStreaming(on: pcId)
        }
    }

    func closeScreenApp(_ appId: String, on pcId: String) {
        Task { [weak self] in
            await self?.screen.closeApp(appId, on: pcId)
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

    func notePictureSurfaceTouched() {
        screen.notePictureSurfaceTouched()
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
