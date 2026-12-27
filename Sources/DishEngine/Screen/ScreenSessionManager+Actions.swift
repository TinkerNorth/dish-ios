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
        let gen = stateGeneration[pcId] ?? 0
        let sessionRevision = wifi.get(pcId)?.sessionRevision
        let response = await wifi.fetchScreen(for: pcId, acceptLanguage: acceptLanguage)
        guard response.httpStatus == 200,
              (stateGeneration[pcId] ?? 0) == gen,
              wifi.get(pcId)?.sessionRevision == sessionRevision else { return response }
        let currentEpoch = snapshots[pcId]?.state?.epoch ?? 0
        if response.epoch > 0, currentEpoch > 0, response.epoch < currentEpoch {
            return response
        }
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

    internal func fulfillPendingSoundResumeIfReady(for pcId: String) async {
        guard pendingSoundResumePcId == pcId else { return }
        pendingSoundResumePcId = nil
        await setSoundHere(true, on: pcId)
    }

    /// Resumes PC sound from Lock Screen / Control Center Play. If the 9876
    /// session dropped while Dish was suspended during a background pause,
    /// triggers a user-initiated reconnect and resumes sound once granted.
    func resumeSoundFromNowPlaying(on pcId: String) async {
        if let conn = wifi.get(pcId), conn.hasLiveSession, conn.screenGranted {
            pendingSoundResumePcId = nil
            await setSoundHere(true, on: pcId)
            return
        }
        pendingSoundResumePcId = pcId
        if let server = wifi.knownServer(pcId) {
            wifi.connect(to: server, intent: .userInitiated)
        }
    }

    private func executePlayApp(appId: String, on pcId: String, cardStaysInView: Bool) async {
        let state = snapshots[pcId]?.state
        let placement = state?.video.placement ?? .none
        if placement == .selfDevice, state?.app?.id == appId {
            emitEvent(.openPictureSurface(pcId: pcId))
            return
        }
        let intent = ScreenDecisions.writeIntent(
            for: .playTile(appId: appId),
            video: placement,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        if intent.video == "self" {
            await releaseOtherPcIfNeeded(except: pcId)
        }
        let result = await performWrite(intent: intent, on: pcId)
        if result.httpStatus == 200 {
            let bound = autoBindUnboundControllers(pcId)
            if result.video.placement == .selfDevice {
                emitEvent(.openPictureSurface(pcId: pcId))
            } else if cardStaysInView, !bound.isEmpty {
                let pcName = wifi.knownServer(pcId)?.name ?? pcId
                emitEvent(.controllersAutoBound(pcId: pcId, pcName: pcName, slotIds: bound))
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
        await releaseOtherPcIfNeeded(except: pcId)
        let result = await performWrite(intent: intent, on: pcId)
        if result.httpStatus == 200, result.video.placement == .selfDevice {
            emitEvent(.openPictureSurface(pcId: pcId))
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
            await releaseOtherPcIfNeeded(except: pcId)
        } else {
            clearPausedSoundMarkers(for: pcId)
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
            schedulePillNoticeRefresh()
        } else if result.httpStatus == 200, enabled, result.audio.location != .selfDevice, result.app != nil {
            if activePicturePcId == pcId {
                updateSnapshot(for: pcId) { $0.soundErrorNoticeUntil = now().addingTimeInterval(Self.transientNoticeSeconds) }
                schedulePillNoticeRefresh()
            } else {
                emitEvent(.soundFailed(pcId: pcId))
            }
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

    /// `Off` under `Sound` on PC detail: ALWAYS writes `audio: "none"`.
    func setSoundOff(on pcId: String) async {
        clearPausedSoundMarkers(for: pcId)
        let state = snapshots[pcId]?.state
        let intent = ScreenDecisions.writeIntent(
            for: .soundOff,
            video: state?.video.placement ?? .none,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        let result = await performWrite(intent: intent, on: pcId)
        if result.httpStatus == 200, result.video.placement == .selfDevice {
            updateSnapshot(for: pcId) { $0.soundOffNoticeUntil = now().addingTimeInterval(Self.transientNoticeSeconds) }
            schedulePillNoticeRefresh()
        }
    }

    /// `Sound with the screen` (`audio: "picture"`).
    func setSoundWithPicture(on pcId: String) async {
        clearPausedSoundMarkers(for: pcId)
        let state = snapshots[pcId]?.state
        let intent = ScreenDecisions.writeIntent(
            for: .soundWithScreen,
            video: state?.video.placement ?? .none,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        _ = await performWrite(intent: intent, on: pcId)
    }

    /// Play card `Stop` button: stops any active picture on the PC (including
    /// another device's or Cast picture per contract) and stops device-routed
    /// sound held on this device.
    func stopStreaming(on pcId: String) async {
        clearPausedSoundMarkers(for: pcId)
        let state = snapshots[pcId]?.state
        let placement = state?.video.placement ?? .none
        let audioHere = state?.audio.location == .selfDevice
        let stopsPicture = placement != .none
        let stopsDeviceSound = audioHere && state?.audio.parsedRoute == .device
        let intent = ScreenWriteIntent(
            video: stopsPicture ? "none" : nil,
            audio: (stopsDeviceSound || (!stopsPicture && audioHere)) ? "none" : nil
        )
        guard !intent.isEmpty else { return }
        _ = await performWrite(intent: intent, on: pcId)
    }

    /// Closing the full-screen Play surface stops the picture here (`video: "none"`).
    func closePictureSurface(on pcId: String) async {
        guard !closingPicturePcIds.contains(pcId),
              snapshots[pcId]?.state?.video.placement == .selfDevice || activePicturePcId == pcId else { return }
        closingPicturePcIds.insert(pcId)
        defer { closingPicturePcIds.remove(pcId) }
        _ = await performWrite(intent: ScreenWriteIntent(video: "none"), on: pcId)
    }

    /// Confirmed `Close app`: calls `DELETE /api/screen/apps/{id}`, keeps picture
    /// open up to 10 s while `closing == true`, and raises `Still running` if
    /// the app hasn't exited within 10 s.
    func closeApp(_ appId: String, on pcId: String) async {
        bumpStateGeneration(for: pcId)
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

    /// Contract: a device shows one PC's picture and plays one PC's sound at a
    /// time. Starting another PC's picture or sound stops the first PC's picture
    /// (`"video":"none"`, plus `"audio":"none"` if device-routed) and any sound
    /// held alone (`"audio":"none"`, never `"picture"`).
    private func releaseOtherPcIfNeeded(except pcId: String) async {
        let otherPicturePc = activePicturePcId != pcId ? activePicturePcId : nil
        let otherSoundPc = activeSoundPcId != pcId ? activeSoundPcId : nil
        if let pausedPc = lastPausedSoundPcId, pausedPc != pcId {
            clearPausedSoundMarkers(for: pausedPc)
        }
        if let picPc = otherPicturePc {
            clearPausedSoundMarkers(for: picPc)
            let stopDeviceAudio = (otherSoundPc == picPc)
                && (snapshots[picPc]?.state?.audio.parsedRoute == .device)
            let intent = ScreenWriteIntent(video: "none", audio: stopDeviceAudio ? "none" : nil)
            _ = await performWrite(intent: intent, on: picPc)
        }
        if let soundPc = otherSoundPc, soundPc != otherPicturePc {
            clearPausedSoundMarkers(for: soundPc)
            let intent = ScreenWriteIntent(audio: "none")
            _ = await performWrite(intent: intent, on: soundPc)
        }
    }

    private func clearPausedSoundMarkers(for pcId: String) {
        if nowPlayingPausedPcId == pcId {
            nowPlayingPausedPcId = nil
        }
        if lastPausedSoundPcId == pcId {
            lastPausedSoundPcId = nil
        }
        if pendingSoundResumePcId == pcId {
            pendingSoundResumePcId = nil
        }
    }

    @discardableResult
    internal func performWrite(intent: ScreenWriteIntent, on pcId: String) async -> ScreenStateResponse {
        guard !intent.isEmpty else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        var viewerDesc: ScreenViewerDescription?
        var keepStreamId: UInt32?
        var preparedClient: ScreenMediaClient?
        if intent.needsViewer {
            let state = snapshots[pcId]?.state
            let alreadySelf = (state?.video.placement == .selfDevice) || (state?.audio.location == .selfDevice)
            if let existing = mediaClients[pcId], let activeId = activeStreamIds[pcId], alreadySelf {
                keepStreamId = activeId
                viewerDesc = existing.makeViewerDescription(display: displayMetrics)
            } else {
                teardownMediaClient(for: pcId)
                preparedClient = prepareMediaClient(for: pcId)
                viewerDesc = preparedClient?.makeViewerDescription(display: displayMetrics)
            }
        }

        let request = ScreenWriteRequest(intent: intent, keep: keepStreamId, viewer: viewerDesc)
        let response = await wifi.writeScreen(for: pcId, request: request, acceptLanguage: acceptLanguage)
        if response.httpStatus == 200 {
            if let preparedClient {
                mediaClients[pcId] = preparedClient
            }
            applyServerState(response, for: pcId)
        } else {
            preparedClient?.stopAsync()
            handleWriteError(response, for: pcId)
        }
        return response
    }

    private func handleWriteError(_ response: ScreenStateResponse, for pcId: String) {
        if response.error == ProtocolConstants.screenErrorNothingPlayable {
            emitEvent(.nothingPlayable(pcId: pcId))
        } else if response.error == ProtocolConstants.screenErrorUnknownTarget {
            emitEvent(.castTargetGone(pcId: pcId))
        }
    }

    internal func stopPictureForBackground(on pcId: String) {
        bumpStateGeneration(for: pcId)
        let stopDeviceAudio = snapshots[pcId]?.state?.audio.location == .selfDevice
            && snapshots[pcId]?.state?.audio.parsedRoute == .device
        closeActivePicture(pcId: pcId)
        teardownMediaClient(for: pcId)
        if activeSoundPcId == pcId {
            activeSoundPcId = nil
        }
        wifi.sendScreenStopBeforeClose(
            for: pcId,
            request: ScreenWriteRequest(video: "none", audio: stopDeviceAudio ? "none" : nil),
            acceptLanguage: acceptLanguage
        )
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
        if activePicturePcId == pcId {
            armPillAutoHideIfEligible()
        }
    }
}
