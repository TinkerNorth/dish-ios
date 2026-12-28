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
        guard fastPath != .none,
              let state = snapshots[pcId]?.state,
              state.video.placement == .selfDevice || state.audio.location == .selfDevice else
        {
            return ScreenStateResponse()
        }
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
        let request = ScreenWriteRequest(
            video: state.video.placement == .selfDevice ? "self" : nil,
            audio: state.audio.location == .selfDevice ? "self" : nil,
            keep: activeStreamIds[pcId],
            viewer: nil,
            sessionMode: resolved.sessionMode,
            quickSettings: resolved,
            displayWidth: displayMetrics.widthPx,
            displayHeight: displayMetrics.heightPx,
            includeAutoResets: true
        )
        let response = await wifi.writeScreen(for: pcId, request: request, acceptLanguage: acceptLanguage)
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
        let response = await wifi.fetchScreenLibrary(for: pcId, ifNoneMatch: etag, acceptLanguage: acceptLanguage)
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
}
