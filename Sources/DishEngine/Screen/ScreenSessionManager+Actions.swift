// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Control-plane actions, media-client synchronization, Cast target polling,
/// pending tile presses, and close-app timers for `ScreenSessionManager`.
package extension ScreenSessionManager {

    // MARK: - Read & Sync State

    @discardableResult
    func refreshScreenState(for pcId: String) async -> ScreenStateResponse {
        let response = await wifi.fetchScreen(for: pcId, acceptLanguage: acceptLanguage)
        guard response.httpStatus == 200 else { return response }
        applyServerState(response, for: pcId)
        await cleanStaleViewerIfNeeded(response, for: pcId)
        return response
    }

    /// Cleans up a stale `video.on == "self"` or `audio.on == "self"` left from
    /// a previous crash/restart when this process owns no open media client.
    private func cleanStaleViewerIfNeeded(_ response: ScreenStateResponse, for pcId: String) async {
        guard !checkedStaleViewer.contains(pcId) else { return }
        checkedStaleViewer.insert(pcId)
        guard mediaClients[pcId] == nil else { return }
        let videoSelf = response.video.placement == .selfDevice
        let soundAloneSelf = response.audio.location == .selfDevice && !videoSelf
        guard videoSelf || soundAloneSelf else { return }
        let intent = ScreenDecisions.writeIntent(
            for: .cleanStaleViewer(videoSelf: videoSelf, soundAloneSelf: soundAloneSelf),
            video: response.video.placement,
            audioRoute: response.audio.parsedRoute,
            hasCurrentApp: response.app != nil
        )
        let cleaned = await wifi.writeScreen(for: pcId, request: ScreenWriteRequest(intent: intent), acceptLanguage: acceptLanguage)
        if cleaned.httpStatus == 200 {
            applyServerState(cleaned, for: pcId)
        }
    }

    // MARK: - User Intents (D-91 `play-states.md` "From an act to the wire")

    /// Pressing an app tile on a Play card or PC page.
    /// If the PC is not connected yet, remembers the press (`Starting…`) and
    /// opens the session so the app starts as soon as the PC answers.
    func pressAppTile(appId: String, on pcId: String, cardStaysInView: Bool) async {
        guard let conn = wifi.get(pcId), conn.hasLiveSession, conn.screenGranted else {
            updateSnapshot(for: pcId) { $0.pendingAppId = appId }
            if let server = wifi.knownServer(pcId) {
                wifi.connect(to: server, intent: .userInitiated)
            }
            return
        }
        await executePlayApp(appId: appId, on: pcId, cardStaysInView: cardStaysInView)
    }

    func clearPendingTile(for pcId: String) {
        guard snapshots[pcId]?.pendingAppId != nil else { return }
        updateSnapshot(for: pcId) { $0.pendingAppId = nil }
    }

    func clearAllPendingTiles() {
        for pcId in Array(snapshots.keys) where snapshots[pcId]?.pendingAppId != nil {
            updateSnapshot(for: pcId) { $0.pendingAppId = nil }
        }
    }

    internal func fulfillPendingTileIfReady(for pcId: String) async {
        guard let appId = snapshots[pcId]?.pendingAppId else { return }
        updateSnapshot(for: pcId) { $0.pendingAppId = nil }
        await executePlayApp(appId: appId, on: pcId, cardStaysInView: false)
    }

    private func executePlayApp(appId: String, on pcId: String, cardStaysInView: Bool) async {
        let state = snapshots[pcId]?.state
        let placement = state?.video.placement ?? .none
        if placement == .selfDevice, state?.app?.id == appId {
            onEvent?(.openPictureSurface(pcId: pcId))
            return
        }
        let intent = ScreenDecisions.writeIntent(
            for: .playTile(appId: appId),
            video: placement,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        if intent.video == "self" {
            await releaseOtherPcAudioIfNeeded(except: pcId)
        }
        let result = await performWrite(intent: intent, on: pcId)
        if result.httpStatus == 200 {
            let bound = autoBindUnboundControllers(pcId)
            if result.video.placement == .selfDevice {
                onEvent?(.openPictureSurface(pcId: pcId))
            } else if cardStaysInView, !bound.isEmpty {
                let pcName = wifi.knownServer(pcId)?.name ?? pcId
                onEvent?(.controllersAutoBound(pcId: pcId, pcName: pcName, slotIds: bound))
            }
        }
    }

    /// `Show here` from Play card context menu or PC page `Show on`.
    func showHere(on pcId: String) async {
        let state = snapshots[pcId]?.state
        let intent = ScreenDecisions.writeIntent(
            for: .showHere,
            video: state?.video.placement ?? .none,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        await releaseOtherPcAudioIfNeeded(except: pcId)
        let result = await performWrite(intent: intent, on: pcId)
        if result.httpStatus == 200, result.video.placement == .selfDevice {
            onEvent?(.openPictureSurface(pcId: pcId))
        }
    }

    /// `Show on` Cast target (`targetId`), `"self"`, or `"none"` (Off).
    func setVideoTarget(_ target: String, on pcId: String) async {
        if target == "self" {
            await showHere(on: pcId)
            return
        }
        let state = snapshots[pcId]?.state
        let act: ScreenAct = target == "none" ? .stopPicture : .showOnCast(targetId: target)
        let intent = ScreenDecisions.writeIntent(
            for: act,
            video: state?.video.placement ?? .none,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        _ = await performWrite(intent: intent, on: pcId)
    }

    /// `Sound here` toggle (`true` -> `"self"`, `false` -> `"none"` when picture is here, else `"picture"`).
    func setSoundHere(_ enabled: Bool, on pcId: String) async {
        let state = snapshots[pcId]?.state
        let placement = state?.video.placement ?? .none
        if enabled {
            await releaseOtherPcAudioIfNeeded(except: pcId)
        } else if nowPlayingPausedPcId == pcId {
            nowPlayingPausedPcId = nil
        }
        let act: ScreenAct = if enabled {
            .soundHereOn
        } else if placement == .selfDevice {
            .soundOff
        } else {
            .soundHereOff
        }
        let intent = ScreenDecisions.writeIntent(
            for: act,
            video: placement,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        let result = await performWrite(intent: intent, on: pcId)
        if result.httpStatus == 200, !enabled, result.video.placement == .selfDevice {
            updateSnapshot(for: pcId) { $0.soundOffNoticeUntil = now().addingTimeInterval(Self.transientNoticeSeconds) }
        }
    }

    /// System pause (Lock Screen / Control Center Pause, headphone unplug, or
    /// permanent audio interruption) ALWAYS writes `audio: "none"` (never `"picture"`).
    func pauseSoundFromSystem(on pcId: String, keepNowPlayingPaused: Bool) async {
        let state = snapshots[pcId]?.state
        if keepNowPlayingPaused {
            nowPlayingPausedPcId = pcId
        } else if nowPlayingPausedPcId == pcId {
            nowPlayingPausedPcId = nil
        }
        let intent = ScreenDecisions.writeIntent(
            for: .systemStoppedSound,
            video: state?.video.placement ?? .none,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        _ = await performWrite(intent: intent, on: pcId)
    }

    /// `Sound with the screen` (`audio: "picture"`).
    func setSoundWithPicture(on pcId: String) async {
        if nowPlayingPausedPcId == pcId {
            nowPlayingPausedPcId = nil
        }
        let state = snapshots[pcId]?.state
        let intent = ScreenDecisions.writeIntent(
            for: .soundWithScreen,
            video: state?.video.placement ?? .none,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        _ = await performWrite(intent: intent, on: pcId)
    }

    /// Play card `Stop` button: stops picture & sound held by this device
    /// (including a Cast picture started by this device).
    func stopStreaming(on pcId: String) async {
        if nowPlayingPausedPcId == pcId {
            nowPlayingPausedPcId = nil
        }
        let state = snapshots[pcId]?.state
        let placement = state?.video.placement ?? .none
        let audioHere = state?.audio.location == .selfDevice
        let stopsPicture = switch placement {
        case .selfDevice: true
        case let .cast(_, _, sentBySelf): sentBySelf
        case .none, .otherDevice: false
        }
        let intent = ScreenWriteIntent(
            video: stopsPicture ? "none" : nil,
            audio: (!stopsPicture && audioHere) ? "none" : nil
        )
        guard !intent.isEmpty else { return }
        _ = await performWrite(intent: intent, on: pcId)
    }

    /// Closing the full-screen Play surface stops the picture here (`video: "none"`).
    func closePictureSurface(on pcId: String) async {
        guard snapshots[pcId]?.state?.video.placement == .selfDevice || activePicturePcId == pcId else { return }
        _ = await performWrite(intent: ScreenWriteIntent(video: "none"), on: pcId)
    }

    /// Confirmed `Close app`: calls `DELETE /api/screen/apps/{id}`, keeps picture
    /// open up to 10 s while `closing == true`, and raises `Still running` if
    /// the app hasn't exited within 10 s.
    func closeApp(_ appId: String, on pcId: String) async {
        updateSnapshot(for: pcId) { $0.closingAppIds.insert(appId) }
        let response = await wifi.closeScreenApp(appId, on: pcId, acceptLanguage: acceptLanguage)
        if response.httpStatus == 200 {
            applyServerState(response, for: pcId)
            armCloseWatch(appId: appId, on: pcId)
        } else {
            updateSnapshot(for: pcId) { $0.closingAppIds.remove(appId) }
        }
    }

    /// Starts 2 s polling of `GET /api/screen/targets` while the PC page's
    /// `Show on` picker is visible.
    func startTargetPolling(for pcId: String) {
        cancelTargetPolling(for: pcId)
        targetPollTasks[pcId] = wifi.startScreenTargetsPolling(for: pcId) { [weak self] targets in
            self?.updateSnapshot(for: pcId) { $0.targets = targets }
        }
    }

    func cancelTargetPolling(for pcId: String) {
        targetPollTasks[pcId]?.cancel()
        targetPollTasks.removeValue(forKey: pcId)
    }

    internal func cancelAllTargetPolling() {
        for task in targetPollTasks.values {
            task.cancel()
        }
        targetPollTasks.removeAll()
    }

    // MARK: - Write execution & Media Client Sync

    private func releaseOtherPcAudioIfNeeded(except pcId: String) async {
        guard let otherPc = activeSoundPcId, otherPc != pcId else { return }
        let intent = ScreenWriteIntent(audio: "none")
        _ = await performWrite(intent: intent, on: otherPc)
    }

    @discardableResult
    internal func performWrite(intent: ScreenWriteIntent, on pcId: String) async -> ScreenStateResponse {
        guard !intent.isEmpty else { return ScreenStateResponse() }
        var viewerDesc: ScreenViewerDescription?
        var preparedClient: ScreenMediaClient?
        if intent.needsViewer {
            let state = snapshots[pcId]?.state
            let alreadySelf = (state?.video.placement == .selfDevice) || (state?.audio.location == .selfDevice)
            if mediaClients[pcId] == nil || activeStreamIds[pcId] == nil || !alreadySelf {
                teardownMediaClient(for: pcId)
                preparedClient = prepareMediaClient(for: pcId)
                viewerDesc = preparedClient?.makeViewerDescription(display: displayMetrics)
            }
        }

        let request = ScreenWriteRequest(intent: intent, viewer: viewerDesc)
        let response = await wifi.writeScreen(for: pcId, request: request, acceptLanguage: acceptLanguage)
        if response.httpStatus == 200 {
            if let preparedClient {
                mediaClients[pcId] = preparedClient
            }
            applyServerState(response, for: pcId)
        } else {
            preparedClient?.stop()
            handleWriteError(response, for: pcId)
        }
        return response
    }

    private func handleWriteError(_ response: ScreenStateResponse, for pcId: String) {
        if response.error == ProtocolConstants.screenErrorNothingPlayable {
            onEvent?(.nothingPlayable(pcId: pcId))
        } else if response.error == ProtocolConstants.screenErrorUnknownTarget {
            onEvent?(.castTargetGone(pcId: pcId))
        }
    }

    internal func stopPictureForBackground(on pcId: String) {
        closeActivePicture(pcId: pcId)
        teardownMediaClient(for: pcId)
        if activeSoundPcId == pcId {
            activeSoundPcId = nil
        }
        let wifi = wifi
        let lang = acceptLanguage
        Task {
            _ = await wifi.writeScreen(for: pcId, request: ScreenWriteRequest(video: "none"), acceptLanguage: lang)
        }
    }

    internal func applyServerState(_ response: ScreenStateResponse, for pcId: String) {
        let previousEpoch = snapshots[pcId]?.lastReportedEndedEpoch ?? 0
        updateSnapshot(for: pcId) { snap in
            snap.state = response
            let stillClosing = Set(response.apps.filter(\.closing).map(\.id))
            snap.closingAppIds = snap.closingAppIds.intersection(stillClosing)
        }
        syncMediaLane(response, for: pcId)
        emitSoundEndedIfNeeded(response, for: pcId, previousEpoch: previousEpoch)
        syncNowPlaying()
    }

    private func syncMediaLane(_ response: ScreenStateResponse, for pcId: String) {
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

        if activeStreamIds[pcId] == stream.id, mediaClients[pcId] != nil {
            return
        }
        openMediaLane(stream: stream, videoHere: videoHere, audioHere: audioHere, for: pcId)
    }

    private func openMediaLane(stream: ScreenStreamDto, videoHere: Bool, audioHere: Bool, for pcId: String) {
        guard let hostIP = wifi.get(pcId)?.server.ip else { return }
        let client = mediaClients[pcId] ?? prepareMediaClient(for: pcId)
        guard let client else { return }
        mediaClients[pcId] = client
        let opened = client.openStream(
            hostIP: hostIP,
            stream: stream,
            videoEnabled: videoHere,
            audioEnabled: audioHere,
            enableAudioHardware: enableAudioHardware
        )
        if opened {
            activeStreamIds[pcId] = stream.id
        } else {
            teardownMediaClient(for: pcId)
        }
    }

    private func prepareMediaClient(for pcId: String) -> ScreenMediaClient? {
        guard let key = wifi.pairingKeyData(for: pcId) else { return nil }
        let callbacks = ScreenMediaCallbacks(
            onStreamEnded: { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.refreshScreenState(for: pcId)
                }
            },
            onStatsUpdated: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.pullMediaStats(for: pcId)
                }
            },
            onPollScreenState: { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.refreshScreenState(for: pcId)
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
        onEvent?(.pictureFailed(pcId: pcId))
        _ = await wifi.writeScreen(for: pcId, request: ScreenWriteRequest(video: "none"), acceptLanguage: acceptLanguage)
        teardownMediaClient(for: pcId)
    }

    private func pullMediaStats(for pcId: String) {
        guard let client = mediaClients[pcId], let stats = client.takeLatestStats() else { return }
        updateSnapshot(for: pcId) { $0.stats = stats }
    }

    internal func teardownMediaClient(for pcId: String) {
        activeStreamIds.removeValue(forKey: pcId)
        if let existing = mediaClients.removeValue(forKey: pcId) {
            existing.stop()
        }
        updateSnapshot(for: pcId) { $0.stats = ScreenStreamStats() }
    }

    internal func closeActivePicture(pcId: String) {
        guard activePicturePcId == pcId else { return }
        activePicturePcId = nil
        stopStillPictureWatch()
        onEvent?(.closePictureSurface(pcId: pcId))
    }

    private func emitSoundEndedIfNeeded(_ response: ScreenStateResponse, for pcId: String, previousEpoch: UInt32) {
        guard let ended = response.ended,
              ended.epoch != 0,
              ended.epoch != previousEpoch,
              ended.parsedWhat == .sound,
              isSceneActive() else { return }
        updateSnapshot(for: pcId) { $0.lastReportedEndedEpoch = ended.epoch }
        let pcName = wifi.knownServer(pcId)?.name ?? pcId
        onEvent?(.soundEnded(pcId: pcId, pcName: pcName, reason: ended.parsedReason))
    }

    private func armCloseWatch(appId: String, on pcId: String) {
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
