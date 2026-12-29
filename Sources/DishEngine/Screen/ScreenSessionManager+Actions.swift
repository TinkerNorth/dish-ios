// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Control-plane actions, media-client synchronization, Cast target polling,
/// pending tile presses, and D-96 two-stage close/force-close for `ScreenSessionManager`.
package extension ScreenSessionManager {

    // MARK: - Read & Sync State

    @discardableResult
    func refreshScreenState(for pcId: String) async -> ScreenStateResponse {
        let gen = stateGeneration[pcId] ?? 0
        let sessionRevision = wifi.get(pcId)?.sessionRevision
        let response = await wifi.fetchScreen(for: pcId, acceptLanguage: acceptLanguage)
        guard response.httpStatus == 200 else { return response }
        // Guard against stale GET responses that raced behind a newer POST/DELETE
        // or a session drop/reconnect (fixes ScreenSessionRegressionTests race).
        guard (stateGeneration[pcId] ?? 0) == gen,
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

    // MARK: - User Intents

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
        if placement == .selfDevice, state?.app?.id == appId, activePicturePcId == pcId, mediaClients[pcId] != nil {
            emitEvent(.openPictureSurface(pcId: pcId))
            return
        }
        var intent = ScreenDecisions.writeIntent(
            for: .playTile(appId: appId),
            video: placement,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        var requestedTargetId: String?
        var requestedTargetName: String?
        if placement == .none,
           let preferred = preferredDestinationByPc[pcId],
           preferred.hasPrefix("cast:")
        {
            intent = ScreenWriteIntent(app: intent.app, video: preferred, audio: intent.audio)
            requestedTargetId = preferred
            requestedTargetName = snapshots[pcId]?.targets.targets.first(where: { $0.id == preferred })?.name
        }
        if intent.video == "self" {
            await releaseOtherPcIfNeeded(except: pcId)
        }
        let result = await performWrite(
            intent: intent,
            on: pcId,
            requestedTargetId: requestedTargetId,
            requestedTargetName: requestedTargetName
        )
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

    func setVideoTarget(_ target: String, on pcId: String) async {
        if target == "self" {
            preferredDestinationByPc[pcId] = "self"
            await showHere(on: pcId)
            return
        }
        let targetName = snapshots[pcId]?.targets.targets.first(where: { $0.id == target })?.name
        if target.hasPrefix("cast:") {
            preferredDestinationByPc[pcId] = target
        }
        let state = snapshots[pcId]?.state
        let act: ScreenAct = target == "none" ? .stopPicture : .showOnCast(targetId: target)
        let intent = ScreenDecisions.writeIntent(
            for: act,
            video: state?.video.placement ?? .none,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        let result = await performWrite(
            intent: intent,
            on: pcId,
            requestedTargetId: target,
            requestedTargetName: targetName
        )
        if result.httpStatus == 200, target.hasPrefix("cast:") {
            let bound = autoBindUnboundControllers(pcId)
            if !bound.isEmpty {
                let pcName = wifi.knownServer(pcId)?.name ?? pcId
                emitEvent(.controllersAutoBound(pcId: pcId, pcName: pcName, slotIds: bound))
            }
        }
    }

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
            scheduleTransientBannerClear()
        } else if result.httpStatus == 200, enabled, result.audio.location != .selfDevice, result.app != nil {
            if activePicturePcId == pcId {
                updateSnapshot(for: pcId) { $0.soundErrorNoticeUntil = now().addingTimeInterval(Self.transientNoticeSeconds) }
                scheduleTransientBannerClear()
            } else {
                emitEvent(.soundFailed(pcId: pcId))
            }
        }
    }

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
            scheduleTransientBannerClear()
        }
    }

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

    /// `Leave stream`: stops viewing here (`video: "none"`) while the app keeps running on the PC.
    func closePictureSurface(on pcId: String) async {
        guard !closingPicturePcIds.contains(pcId),
              snapshots[pcId]?.state?.video.placement == .selfDevice || activePicturePcId == pcId else { return }
        closingPicturePcIds.insert(pcId)
        defer { closingPicturePcIds.remove(pcId) }
        if await leaveCurrentStreamV8IfActive(on: pcId) {
            return
        }
        _ = await performWrite(intent: ScreenWriteIntent(video: "none"), on: pcId)
    }

    /// Stage 1 of D-96 reliable app close: sends `DELETE /api/screen/apps/{id}`,
    /// waits up to 8 s, and raises `<App> is still running.` + `Force close` if
    /// the app hasn't exited (refuses `desktop` unconditionally).
    func closeApp(_ appId: String, on pcId: String) async {
        guard appId != ScreenDecisions.desktopAppId else { return }
        bumpStateGeneration(for: pcId)
        let appName = snapshots[pcId]?.state?.apps.first(where: { $0.id == appId })?.name ?? appId
        updateSnapshot(for: pcId) { snap in
            snap.closingAppIds.insert(appId)
            if snap.stillRunningAppId == appId {
                snap.stillRunningAppId = nil
                snap.stillRunningAppName = nil
            }
        }
        let response = await wifi.closeScreenApp(appId, on: pcId, force: false, acceptLanguage: acceptLanguage)
        if response.httpStatus == 200 {
            applyServerState(response, for: pcId)
            let appDto = response.apps.first { $0.id == appId }
            if appDto?.running == true {
                if appDto?.isStillRunning == true {
                    updateSnapshot(for: pcId) { snap in
                        snap.closingAppIds.remove(appId)
                        snap.stillRunningAppId = appId
                        snap.stillRunningAppName = appDto?.name.isEmpty == false ? appDto?.name : appName
                    }
                } else {
                    armCloseWatch(appId: appId, appName: appName, on: pcId)
                }
            } else {
                updateSnapshot(for: pcId) { $0.closingAppIds.remove(appId) }
            }
        } else {
            updateSnapshot(for: pcId) { $0.closingAppIds.remove(appId) }
        }
    }

    /// Stage 2 of D-96 reliable app close: escalated `DELETE /api/screen/apps/{id}?force=true`
    /// after second explicit confirmation when the app refused graceful close (never Desktop).
    func forceCloseApp(_ appId: String, on pcId: String) async {
        guard appId != ScreenDecisions.desktopAppId else { return }
        bumpStateGeneration(for: pcId)
        cancelCloseWatch(for: pcId)
        let appName = snapshots[pcId]?.stillRunningAppName
            ?? snapshots[pcId]?.state?.apps.first(where: { $0.id == appId })?.name
            ?? appId
        updateSnapshot(for: pcId) { snap in
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
            snap.stillRunningNoticeUntil = nil
            snap.closingAppIds.insert(appId)
        }
        let response = await wifi.closeScreenApp(appId, on: pcId, force: true, acceptLanguage: acceptLanguage)
        if response.httpStatus == 200 {
            applyServerState(response, for: pcId)
            let appDto = response.apps.first { $0.id == appId }
            if appDto?.running == true {
                armCloseWatch(appId: appId, appName: appName, on: pcId)
            } else {
                updateSnapshot(for: pcId) { $0.closingAppIds.remove(appId) }
            }
        } else {
            updateSnapshot(for: pcId) { $0.closingAppIds.remove(appId) }
        }
    }

    /// Dismisses the `<App> is still running.` escalation banner without force-closing.
    func dismissStillRunningNotice(on pcId: String) {
        updateSnapshot(for: pcId) { snap in
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
            snap.stillRunningNoticeUntil = nil
        }
    }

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
    internal func performWrite(
        intent: ScreenWriteIntent,
        on pcId: String,
        requestedTargetId: String? = nil,
        requestedTargetName: String? = nil
    ) async -> ScreenStateResponse {
        guard !intent.isEmpty else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let targetAppId = intent.app ?? snapshots[pcId]?.state?.app?.id
        let quick = resolvedSettingsForStream?(pcId, targetAppId) ?? quickSettingsForPc(pcId)
        let viewerInfo = prepareWriteViewer(intent: intent, on: pcId, quick: quick)
        let request = ScreenWriteRequest(
            intent: intent,
            keep: viewerInfo.keepStreamId,
            viewer: viewerInfo.viewer,
            quickSettings: quick,
            displayWidth: displayMetrics.widthPx,
            displayHeight: displayMetrics.heightPx,
            includeAutoResets: viewerInfo.keepStreamId != nil
        )
        let response = await wifi.writeScreen(for: pcId, request: request, acceptLanguage: acceptLanguage)
        if response.httpStatus == 200 {
            if let preparedClient = viewerInfo.preparedClient {
                mediaClients[pcId] = preparedClient
            }
            applyServerState(response, for: pcId)
        } else {
            viewerInfo.preparedClient?.stopAsync()
            handleWriteError(
                response,
                for: pcId,
                requestedTargetId: requestedTargetId,
                requestedTargetName: requestedTargetName
            )
        }
        return response
    }

    private func prepareWriteViewer(
        intent: ScreenWriteIntent,
        on pcId: String,
        quick: StreamQuickSettings
    ) -> (viewer: ScreenViewerDescription?, keepStreamId: UInt32?, preparedClient: ScreenMediaClient?) {
        guard intent.needsViewer else { return (nil, nil, nil) }
        let link = currentLinkKind()
        let state = snapshots[pcId]?.state
        let alreadySelf = (state?.video.placement == .selfDevice) || (state?.audio.location == .selfDevice)
        if let existing = mediaClients[pcId], let activeId = activeStreamIds[pcId], alreadySelf {
            let desc = existing.makeViewerDescription(display: displayMetrics, link: link, quickSettings: quick)
            return (desc, activeId, nil)
        }
        teardownMediaClient(for: pcId)
        let prepared = prepareMediaClient(for: pcId)
        let desc = prepared?.makeViewerDescription(display: displayMetrics, link: link, quickSettings: quick)
        return (desc, nil, prepared)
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
}
