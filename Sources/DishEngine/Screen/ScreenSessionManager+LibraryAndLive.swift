// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// D-103 live mid-stream reconfiguration (`POST /api/screen { keep, quickSettings }`),
/// D-104 conditional library refresh (`GET /api/screen/library` + `If-None-Match`),
/// and 2 Hz telemetry polling timer extracted from `ScreenSessionManager`.
package extension ScreenSessionManager {

    /// Applies resolved D-103 stream settings live mid-stream over Satellite
    /// Protocol 7 (`POST /api/screen { keep, sessionMode, quickSettings }`),
    /// always emitting explicit reset sentinels so reverting any knob to Auto
    /// or `Reset to default` clears Satellite's live overrides cleanly.
    @discardableResult
    func applyLiveQuickSettings(
        _ resolved: StreamQuickSettings,
        fastPath: StreamReconfigureFastPath,
        on pcId: String
    ) async -> ScreenStateResponse {
        guard fastPath != .none else { return ScreenStateResponse() }
        let state = snapshots[pcId]?.state
        let v8Id = activeV8StreamId(for: pcId)
        let isLocalActive = (state?.video.placement == .selfDevice)
            || (state?.audio.location == .selfDevice)
            || (v8Id != nil && mediaClients[pcId] != nil)
        guard isLocalActive else { return ScreenStateResponse() }
        let pillStatus: PictureReconfigureStatus? = switch fastPath {
        case .none, .fastPath1: nil
        case .fastPath2: .applying
        case .fastPath3: .switching
        }
        if let pillStatus {
            updateSnapshot(for: pcId) { $0.reconfiguringStatus = pillStatus }
        }
        defer {
            if pillStatus != nil {
                updateSnapshot(for: pcId) { $0.reconfiguringStatus = nil }
            }
        }
        bumpStateGeneration(for: pcId)
        if restGateway.speaksProtocol8(for: pcId), let v8Id {
            return await applyLiveQuickSettingsV8(resolved, fastPath: fastPath, streamId: v8Id, on: pcId)
        }
        let keepDeviceAudio = state?.audio.location == .selfDevice && state?.audio.parsedRoute == .device
        let request = ScreenWriteRequest(
            video: state?.video.placement == .selfDevice ? "self" : nil,
            audio: keepDeviceAudio ? "self" : nil,
            keep: activeStreamIds[pcId],
            viewer: nil,
            sessionMode: resolved.sessionMode,
            quickSettings: resolved,
            displayWidth: displayMetrics.widthPx,
            displayHeight: displayMetrics.heightPx,
            includeAutoResets: true
        )
        let response = await restGateway.writeScreen(for: pcId, request: request, acceptLanguage: acceptLanguage)
        if response.httpStatus == 200 {
            applyServerState(response, for: pcId)
        }
        return response
    }

    /// D-104 conditional `GET /api/screen/library` refresh with `If-None-Match` / `304`.
    @discardableResult
    func refreshLibrary(for pcId: String, force: Bool = false) async -> ScreenLibraryResponse {
        updateSnapshot(for: pcId) { $0.scanningLibrary = true }
        defer {
            updateSnapshot(for: pcId) { $0.scanningLibrary = false }
        }
        let etag = force ? nil : libraryEtags[pcId]
        let response = await restGateway.fetchScreenLibrary(for: pcId, ifNoneMatch: etag, acceptLanguage: acceptLanguage)
        if response.notModified {
            return response
        }
        if response.httpStatus == 200 {
            if let freshTag = response.etag {
                libraryEtags[pcId] = freshTag
            }
            updateSnapshot(for: pcId) { $0.libraryApps = response.apps }
        }
        return response
    }

    func startTelemetryTimerIfNeeded() {
        guard telemetryTimerTask == nil else { return }
        telemetry.update(telemetrySnapshot())
        telemetryTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self else { return }
                guard activePicturePcId != nil || activeSoundPcId != nil else {
                    telemetry.reset()
                    telemetryTimerTask = nil
                    return
                }
                telemetry.update(telemetrySnapshot())
            }
        }
    }

    func stopTelemetryTimerIfIdle() {
        guard activePicturePcId == nil, activeSoundPcId == nil else { return }
        telemetryTimerTask?.cancel()
        telemetryTimerTask = nil
        telemetry.reset()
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
        targetPollTasks[pcId] = restGateway.startScreenTargetsPolling(for: pcId) { [weak self] targets in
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

    // MARK: - Now Playing

    internal func wireNowPlaying() {
        nowPlaying.setHandlers(
            onPlay: { [weak self] in
                guard let self, let pcId = nowPlayingPausedPcId ?? activeSoundPcId ?? lastPausedSoundPcId else { return }
                nowPlayingPausedPcId = nil
                lastPausedSoundPcId = nil
                Task { [weak self] in
                    await self?.resumeSoundFromNowPlaying(on: pcId)
                }
            },
            onPause: { [weak self] in
                guard let self, let pcId = activeSoundPcId else { return }
                nowPlayingPausedPcId = pcId
                lastPausedSoundPcId = pcId
                nowPlaying.update(title: nowPlayingTitle, playing: false)
                Task { [weak self] in
                    await self?.pauseSoundFromSystem(on: pcId, keepNowPlayingPaused: true)
                }
            }
        )
    }

    internal func syncNowPlaying() {
        if let activePc = activeSoundPcId, restGateway.linkInfo(for: activePc).hasLiveSession {
            nowPlaying.update(title: nowPlayingTitle, playing: true)
        } else if let pausedPc = nowPlayingPausedPcId,
                  restGateway.linkInfo(for: pausedPc).hasLiveSession,
                  restGateway.linkInfo(for: pausedPc).screenGranted
        {
            nowPlaying.update(title: nowPlayingTitle, playing: false)
        } else {
            nowPlayingPausedPcId = nil
            nowPlaying.clear()
        }
    }
}
