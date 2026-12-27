// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Media lane lifecycle, decoder/stats synchronization, 3-second PlayPill
/// auto-hide, and one-shot UI event delivery for `ScreenSessionManager`.
package extension ScreenSessionManager {

    // MARK: - 3 s PlayPill auto-hide & UI events

    internal func emitEvent(_ event: ScreenUiEvent) {
        pendingUiEvent = ScreenEventEnvelope(event: event)
        onEvent?(event)
    }

    func consumeUiEvent(_ id: UUID) {
        if pendingUiEvent?.id == id {
            pendingUiEvent = nil
        }
    }

    func notePictureSurfaceTouched() {
        if pillMenuOpen {
            pillMenuOpen = false
        }
        if picturePillHidden {
            picturePillHidden = false
        }
        armPillAutoHideIfEligible()
    }

    func setPicturePillMenuOpen(_ open: Bool) {
        pillMenuOpen = open
        if open {
            cancelPillAutoHide()
        } else {
            armPillAutoHideIfEligible()
        }
    }

    func setPictureVoiceOverActive(_ active: Bool) {
        voiceOverActive = active
        if active {
            cancelPillAutoHide()
        } else {
            armPillAutoHideIfEligible()
        }
    }

    internal func armPillAutoHideIfEligible() {
        pillHideTask?.cancel()
        pillHideTask = nil
        guard activePicturePcId != nil, !pillMenuOpen, !voiceOverActive, currentPictureStatus() == nil else {
            if picturePillHidden {
                picturePillHidden = false
            }
            return
        }
        pillHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.pillAutoHideSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            if activePicturePcId != nil, !pillMenuOpen, !voiceOverActive, currentPictureStatus() == nil {
                picturePillHidden = true
            }
        }
    }

    internal func cancelPillAutoHide() {
        pillHideTask?.cancel()
        pillHideTask = nil
        pillNoticeTask?.cancel()
        pillNoticeTask = nil
        if picturePillHidden {
            picturePillHidden = false
        }
    }

    internal func schedulePillNoticeRefresh() {
        armPillAutoHideIfEligible()
        pillNoticeTask?.cancel()
        pillNoticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((Self.transientNoticeSeconds + 0.1) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            armPillAutoHideIfEligible()
        }
    }

    internal func currentPictureStatus() -> PicturePillStatus? {
        guard let pcId = activePicturePcId else { return nil }
        let snap = snapshots[pcId] ?? PcScreenSnapshot()
        let currentTime = now()
        if snap.state?.app?.isStarting == true || (!snap.stats.hasPicture && !snap.stats.stalled && !snap.stats.videoBlocked) {
            return .starting
        }
        if snap.stats.stalled {
            return .stoppedResponding
        }
        if snap.stats.videoBlocked {
            return .screenNotAvailable
        }
        if !snap.closingAppIds.isEmpty {
            return .closing
        }
        if let until = snap.stillRunningNoticeUntil, until > currentTime {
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

    // MARK: - Media Client Sync & Teardown

    internal func syncMediaLane(_ response: ScreenStateResponse, for pcId: String) {
        let videoHere = response.video.placement == .selfDevice
        let audioHere = response.audio.location == .selfDevice

        if videoHere {
            if activePicturePcId != pcId {
                activePicturePcId = pcId
                startStillPictureWatch()
            }
        } else if activePicturePcId == pcId {
            closeActivePicture(pcId: pcId)
        }

        if audioHere {
            activeSoundPcId = pcId
            if nowPlayingPausedPcId == pcId {
                nowPlayingPausedPcId = nil
            }
        } else if activeSoundPcId == pcId {
            activeSoundPcId = nil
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
        openMediaLane(stream: stream, videoHere: videoHere, audioHere: audioHere, for: pcId)
    }

    private func openMediaLane(stream: ScreenStreamDto, videoHere: Bool, audioHere: Bool, for pcId: String) {
        guard let conn = wifi.get(pcId) else { return }
        let hostIP = conn.server.ip
        let client = mediaClients[pcId] ?? prepareMediaClient(for: pcId)
        guard let client else { return }
        mediaClients[pcId] = client
        let opened = client.openStreamAsync(
            hostIP: hostIP,
            stream: stream,
            videoEnabled: videoHere,
            audioEnabled: audioHere,
            enableAudioHardware: enableAudioHardware
        )
        if opened {
            client.publishDescriptorMetadata(
                from: stream,
                hostScreen: conn.hostScreenCapabilities,
                hostSound: conn.hostSoundCapabilities
            )
            activeStreamIds[pcId] = stream.id
            startTelemetryTimerIfNeeded()
        } else {
            teardownMediaClient(for: pcId)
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
            onStreamEnded: { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleRefresh(for: pcId)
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

    private func pullMediaStats(for pcId: String) {
        guard let client = mediaClients[pcId], let stats = client.takeLatestStats() else { return }
        let hadPicture = snapshots[pcId]?.stats.hasPicture ?? false
        let wasStalled = snapshots[pcId]?.stats.stalled ?? false
        let wasBlocked = snapshots[pcId]?.stats.videoBlocked ?? false
        updateSnapshot(for: pcId) { $0.stats = stats }
        if activePicturePcId == pcId,
           stats.hasPicture != hadPicture || stats.stalled != wasStalled || stats.videoBlocked != wasBlocked
        {
            armPillAutoHideIfEligible()
        }
    }

    internal func teardownMediaClient(for pcId: String) {
        activeStreamIds.removeValue(forKey: pcId)
        statsPullPending.removeValue(forKey: pcId)
        if let existing = mediaClients.removeValue(forKey: pcId) {
            existing.stopAsync()
        }
        updateSnapshot(for: pcId) { $0.stats = ScreenStreamStats() }
        stopTelemetryTimerIfIdle()
    }

    internal func closeActivePicture(pcId: String) {
        guard activePicturePcId == pcId else { return }
        activePicturePcId = nil
        stopStillPictureWatch()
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

    internal func armCloseWatch(appId: String, on pcId: String) {
        cancelCloseWatch(for: pcId)
        closeWatchTasks[pcId] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.closeAppWatchSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            let stillOpen = snapshots[pcId]?.state?.apps.first(where: { $0.id == appId })?.running == true
            updateSnapshot(for: pcId) { snap in
                snap.closingAppIds.remove(appId)
                if stillOpen {
                    snap.stillRunningNoticeUntil = now().addingTimeInterval(Self.transientNoticeSeconds)
                }
            }
            if activePicturePcId == pcId {
                schedulePillNoticeRefresh()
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
