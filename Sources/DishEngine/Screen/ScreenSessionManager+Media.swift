// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import DishCore
import Foundation

/// Media lane lifecycle, 2 Hz leaf telemetry publishing, D-96 zero-chrome-at-rest
/// command overlay auto-hide (4.0 s), 8 s close-app escalation, and one-shot UI
/// event delivery for `ScreenSessionManager`.
package extension ScreenSessionManager {

    // MARK: - D-96 Command Overlay (Zero Chrome At Rest, 4 s Auto-Dismiss)

    internal func emitEvent(_ event: ScreenUiEvent) {
        if pendingUiEvent == nil {
            pendingUiEvent = ScreenEventEnvelope(event: event)
        } else {
            queuedUiEvents.append(event)
        }
        onEvent?(event)
    }

    func consumeUiEvent(_ id: UUID) {
        if pendingUiEvent?.id == id {
            if queuedUiEvents.isEmpty {
                pendingUiEvent = nil
            } else {
                pendingUiEvent = ScreenEventEnvelope(event: queuedUiEvents.removeFirst())
            }
        }
    }

    private func applyOverlayEvent(_ event: PlayOverlayEvent) {
        var stack = playOverlayStack
        let effect = reducePlayOverlay(&stack, event)
        if stack != playOverlayStack {
            playOverlayStack = stack
        }
        if pictureOverlayVisible != stack.isCommandBarVisible {
            pictureOverlayVisible = stack.isCommandBarVisible
        }
        switch effect {
        case .armAutoHide:
            armOverlayAutoHideIfEligible()
        case .cancelAutoHide:
            overlayTimerGeneration &+= 1
            overlayHideTask?.cancel()
            overlayHideTask = nil
        case .none:
            break
        }
    }

    /// Tapping unobstructed video ground toggles the command overlay on/off.
    func togglePictureOverlay() {
        if playOverlayStack.isCommandBarVisible {
            dismissPictureOverlay()
        } else {
            summonPictureOverlay()
        }
    }

    /// Explicitly summons the translucent command overlay and arms the 4 s timer.
    func summonPictureOverlay(initialFocus: PlayOverlayControlID? = nil) {
        applyOverlayEvent(.summonCommandBar(initialFocus: initialFocus))
    }

    /// Immediately dismisses the command overlay back to clean zero-chrome video.
    func dismissPictureOverlay() {
        overlayPaused = false
        applyOverlayEvent(.dismissAll)
    }

    func openPlayOverlaySubmenu(_ submenu: PlayOverlaySubmenu, from opener: PlayOverlayControlID?) {
        applyOverlayEvent(.openSubmenu(submenu, from: opener))
    }

    func closePlayOverlaySubmenu(_ submenu: PlayOverlaySubmenu) {
        applyOverlayEvent(.closeSubmenu(submenu))
    }

    func openPlayOverlayConfirmation(_ confirmation: PlayOverlayConfirmation) {
        applyOverlayEvent(.openConfirmation(confirmation))
    }

    func dismissPlayOverlayConfirmation() {
        applyOverlayEvent(.dismissConfirmation)
    }

    func handlePlayOverlayBack(summonWhenEmpty: Bool = false) {
        applyOverlayEvent(.popBack(summonWhenEmpty: summonWhenEmpty))
    }

    func setPlayOverlayHold(_ hold: OverlayAutoHideHold, active: Bool) {
        applyOverlayEvent(.setHold(hold, active: active))
    }

    /// Resets the 4 s inactivity timer when the user interacts inside the overlay
    /// (e.g., toggling Telemetry or Sound) without closing it.
    func notePictureOverlayInteraction() {
        applyOverlayEvent(.noteInteraction)
    }

    /// Legacy alias: summons/toggles overlay on surface touch.
    func notePictureSurfaceTouched() {
        togglePictureOverlay()
    }

    /// Pauses or resumes the 4 s auto-hide timer while a confirmation dialog
    /// (`Close app` / `Force close`) or submenu is open (`NAV-IOS-5`, `NAV-TVOS-4`:
    /// NEVER fabricates `pictureOverlayVisible = true` when hidden!).
    func setPictureOverlayPaused(_ paused: Bool) {
        overlayPaused = paused
        applyOverlayEvent(.setHold(.modalSheet, active: paused))
    }

    /// Alias kept for existing callers/tests.
    func setPicturePillMenuOpen(_ open: Bool) {
        setPictureOverlayPaused(open)
    }

    /// VoiceOver active pauses auto-hide while the overlay is open (D-96).
    func setPictureVoiceOverActive(_ active: Bool) {
        voiceOverActive = active
        applyOverlayEvent(.setHold(.voiceOver, active: active))
    }

    internal func armOverlayAutoHideIfEligible() {
        overlayTimerGeneration &+= 1
        let generation = overlayTimerGeneration
        overlayHideTask?.cancel()
        overlayHideTask = nil
        let hasActivePicture = activePicturePcId != nil || hasExternalActivePicture()
        guard hasActivePicture,
              playOverlayStack.isCommandBarVisible,
              !playOverlayStack.isAutoHideHeld,
              !overlayPaused,
              !voiceOverActive else { return }
        let delayNs = UInt64(max(overlayAutoHideDuration, 0.05) * 1_000_000_000)
        overlayHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self, overlayTimerGeneration == generation else { return }
            let stillActive = activePicturePcId != nil || hasExternalActivePicture()
            if stillActive, playOverlayStack.isCommandBarVisible, !playOverlayStack.isAutoHideHeld, !overlayPaused, !voiceOverActive {
                applyOverlayEvent(.autoHideFired)
            }
        }
    }

    internal func resetOverlayState() {
        overlayTimerGeneration &+= 1
        overlayHideTask?.cancel()
        overlayHideTask = nil
        bannerNoticeTask?.cancel()
        bannerNoticeTask = nil
        overlayPaused = false
        playOverlayStack = PlayOverlayStack()
        if pictureOverlayVisible {
            pictureOverlayVisible = false
        }
    }

    internal func scheduleTransientBannerClear() {
        bannerNoticeTask?.cancel()
        bannerNoticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((Self.transientNoticeSeconds + 0.1) * 1_000_000_000))
            guard !Task.isCancelled, let self, let pcId = activePicturePcId else { return }
            let currentTime = now()
            updateSnapshot(for: pcId) { snap in
                if let until = snap.soundErrorNoticeUntil, until <= currentTime {
                    snap.soundErrorNoticeUntil = nil
                }
                if let until = snap.soundOffNoticeUntil, until <= currentTime {
                    snap.soundOffNoticeUntil = nil
                }
                if let until = snap.stillRunningNoticeUntil, until <= currentTime {
                    snap.stillRunningNoticeUntil = nil
                }
            }
        }
    }

    internal func currentPictureStatus() -> PicturePillStatus? {
        guard let pcId = activePicturePcId else { return nil }
        let snap = snapshots[pcId] ?? PcScreenSnapshot()
        let currentTime = now()
        if let reconfig = snap.reconfiguringStatus {
            return reconfig == .applying ? .applying : .switching
        }
        if snap.state?.app?.isStarting == true || (!snap.hasPicture && !snap.stalled && !snap.videoBlocked) {
            return .starting
        }
        if snap.stalled {
            return .stoppedResponding
        }
        if snap.videoBlocked {
            return .screenNotAvailable
        }
        if !snap.closingAppIds.isEmpty {
            return .closing
        }
        if snap.stillRunningAppId != nil || (snap.stillRunningNoticeUntil.map { $0 > currentTime } ?? false) {
            return .stillRunning
        }
        if let until = snap.soundErrorNoticeUntil, until > currentTime {
            return .couldntPlaySound
        }
        if let until = snap.soundOffNoticeUntil, until > currentTime {
            return .soundOff
        }
        return nil
    }

    // MARK: - Media Client Sync & Non-Blocking Teardown

    internal func syncMediaLane(_ response: ScreenStateResponse, for pcId: String) {
        let videoHere = response.video.placement == .selfDevice
        let audioHere = response.audio.location == .selfDevice
        let preserveV8 = !videoHere && response.stream == nil && shouldPreserveV8MediaLane(response, for: pcId)
        updateActivePictureAndSoundFlags(pcId: pcId, videoHere: videoHere, audioHere: audioHere, preserveV8: preserveV8)
        if preserveV8 {
            return
        }
        guard videoHere || audioHere, let stream = response.stream else {
            teardownMediaClient(for: pcId)
            return
        }
        if activeStreamIds[pcId] == stream.id, let client = mediaClients[pcId] {
            let conn = wifi.get(pcId)
            client.publishDescriptorMetadata(
                from: stream,
                hostScreen: conn?.hostScreenCapabilities,
                hostSound: conn?.hostSoundCapabilities
            )
            if !client.updateMediaAsync(
                stream: stream,
                videoEnabled: videoHere,
                audioEnabled: audioHere,
                enableAudioHardware: enableAudioHardware
            ) {
                teardownMediaClient(for: pcId)
            }
            return
        }
        openMediaLane(stream: stream, videoHere: videoHere, audioEnabled: audioHere, for: pcId)
    }

    private func updateActivePictureAndSoundFlags(pcId: String, videoHere: Bool, audioHere: Bool, preserveV8: Bool) {
        if videoHere {
            if activePicturePcId != pcId {
                activePicturePcId = pcId
                resetOverlayState()
                startStillPictureWatch()
            }
        } else if activePicturePcId == pcId, !preserveV8 {
            closeActivePicture(pcId: pcId)
        }
        if audioHere {
            activeSoundPcId = pcId
            if nowPlayingPausedPcId == pcId {
                nowPlayingPausedPcId = nil
            }
        } else if activeSoundPcId == pcId, !preserveV8 {
            activeSoundPcId = nil
        }
    }

    internal func prepareMediaClient(for pcId: String) -> ScreenMediaClient? {
        guard let key = wifi.pairingKeyData(for: pcId) else { return nil }
        let pending = statsPullPending[pcId] ?? {
            let flag = AtomicBool(false)
            statsPullPending[pcId] = flag
            return flag
        }()
        let callbacks = ScreenMediaCallbacks(
            onStreamEnded: { [weak self] reason in
                Task { @MainActor [weak self] in
                    self?.handleMediaStreamEnded(reason: reason, for: pcId)
                }
            },
            onStatsUpdated: { [weak self] in
                guard !pending.getAndSet(true) else { return }
                Task { @MainActor [weak self] in
                    pending.set(false)
                    self?.pullMediaStats(for: pcId)
                }
            },
            onPollScreenState: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleRefresh(for: pcId)
                }
            },
            onDecoderFatalError: { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.handleDecoderFailure(for: pcId)
                }
            },
            onAudioSystemStop: { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.pauseSoundFromSystem(on: pcId, keepNowPlayingPaused: false)
                }
            }
        )
        return ScreenMediaClient(pairingKey: key, callbacks: callbacks)
    }

    private func handleDecoderFailure(for pcId: String) async {
        updateSnapshot(for: pcId) { $0.pictureFailedNotice = true }
        emitEvent(.pictureFailed(pcId: pcId))
        _ = await wifi.writeScreen(for: pcId, request: ScreenWriteRequest(video: "none"), acceptLanguage: acceptLanguage)
        teardownMediaClient(for: pcId)
    }

    /// Stores fresh stats in `@ObservationIgnored` storage and publishes into
    /// the isolated leaf `telemetry` store at <= 2 Hz, touching `snapshots` ONLY
    /// when coarse status flags (`hasPicture`/`stalled`/`videoBlocked`) change.
    internal func pullMediaStats(for pcId: String) {
        guard let client = mediaClients[pcId], let stats = client.takeLatestStats() else { return }
        applyIncomingStats(stats, for: pcId)
    }

    /// Test & runtime funnel publishing coarse status transitions immediately
    /// while throttling numeric telemetry updates to 2 Hz on the isolated leaf.
    func applyIncomingStats(_ stats: ScreenStreamStats, for pcId: String) {
        rawTelemetry[pcId] = stats
        let snap = snapshots[pcId] ?? PcScreenSnapshot()
        let structuralChanged = stats.hasPicture != snap.hasPicture
            || stats.stalled != snap.stalled
            || stats.videoBlocked != snap.videoBlocked
        if structuralChanged {
            updateSnapshot(for: pcId) { copy in
                copy.hasPicture = stats.hasPicture
                copy.stalled = stats.stalled
                copy.videoBlocked = stats.videoBlocked
            }
        }
        let currentTime = now()
        let lastPub = lastTelemetryPublishAt[pcId]
        let dueForPublish = structuralChanged
            || lastPub == nil
            || currentTime.timeIntervalSince(lastPub ?? .distantPast) >= Self.telemetryPublishIntervalSeconds
        if dueForPublish {
            lastTelemetryPublishAt[pcId] = currentTime
            telemetry.setStats(stats, for: pcId)
        }
    }

    /// Returns the newest `CMVideoFormatDescription` decoded for `pcId` (draining
    /// the lock-free mailbox and retaining the latest box until stream teardown so
    /// repeated display-criteria sync checks stay idempotent).
    func activeVideoFormatDescription(for pcId: String? = nil) -> CMVideoFormatDescription? {
        guard let targetId = pcId ?? activePicturePcId else { return nil }
        guard let client = mediaClients[targetId] else {
            cachedFormatDescriptions.removeValue(forKey: targetId)
            return nil
        }
        if let fresh = client.formatDescriptionMailbox.takeLatest() {
            cachedFormatDescriptions[targetId] = fresh
        }
        return cachedFormatDescriptions[targetId]?.formatDescription
    }

    internal func teardownMediaClient(for pcId: String) {
        activeStreamIds.removeValue(forKey: pcId)
        activeV8StreamIds.removeValue(forKey: pcId)
        activeAudioRouteByPc.removeValue(forKey: pcId)
        activeAudioSourceByPc.removeValue(forKey: pcId)
        statsPullPending.removeValue(forKey: pcId)
        cachedFormatDescriptions.removeValue(forKey: pcId)
        if let existing = mediaClients.removeValue(forKey: pcId) {
            existing.stopAsync()
        }
        rawTelemetry.removeValue(forKey: pcId)
        lastTelemetryPublishAt.removeValue(forKey: pcId)
        telemetry.removeStats(for: pcId)
        updateSnapshot(for: pcId) { snap in
            snap.hasPicture = false
            snap.stalled = false
            snap.videoBlocked = false
        }
        stopTelemetryTimerIfIdle()
    }

    internal func closeActivePicture(pcId: String) {
        guard activePicturePcId == pcId else { return }
        activePicturePcId = nil
        stopStillPictureWatch()
        onPictureSessionEnded?(pcId)
        emitEvent(.closePictureSurface(pcId: pcId))
    }

    internal func emitSoundEndedIfNeeded(_ response: ScreenStateResponse, for pcId: String, previousEpoch: UInt32) {
        guard let ended = response.ended,
              ended.epoch != 0,
              ended.epoch != previousEpoch,
              ended.parsedWhat == .sound,
              isSceneActive() else { return }
        updateSnapshot(for: pcId) { $0.lastReportedEndedEpoch = ended.epoch }
        let pcName = wifi.knownServer(pcId)?.name ?? pcId
        emitEvent(.soundEnded(pcId: pcId, pcName: pcName, reason: ended.parsedReason))
    }

    /// D-96 8-second graceful close watch: if the app is still running after 8 s,
    /// surfaces `<App> is still running.` with inline `Force close` escalation
    /// that stays until dismissed, forced, or the app exits.
    internal func armCloseWatch(appId: String, appName: String, on pcId: String) {
        cancelCloseWatch(for: pcId)
        let delayNs = UInt64(max(closeAppWatchDuration, 0.05) * 1_000_000_000)
        closeWatchTasks[pcId] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self else { return }
            let appDto = snapshots[pcId]?.state?.apps.first { $0.id == appId }
            let stillOpen = appDto?.running == true
            updateSnapshot(for: pcId) { snap in
                snap.closingAppIds.remove(appId)
                if stillOpen {
                    snap.stillRunningAppId = appId
                    snap.stillRunningAppName = appDto?.name.isEmpty == false ? appDto?.name : appName
                    snap.stillRunningNoticeUntil = now().addingTimeInterval(Self.transientNoticeSeconds)
                }
            }
        }
    }

    internal func cancelCloseWatch(for pcId: String) {
        closeWatchTasks[pcId]?.cancel()
        closeWatchTasks.removeValue(forKey: pcId)
    }

    internal func updateSnapshot(for pcId: String, _ mutate: (inout PcScreenSnapshot) -> Void) {
        var copy = snapshots[pcId] ?? PcScreenSnapshot()
        mutate(&copy)
        if copy != snapshots[pcId] {
            snapshots[pcId] = copy
        }
    }
}
