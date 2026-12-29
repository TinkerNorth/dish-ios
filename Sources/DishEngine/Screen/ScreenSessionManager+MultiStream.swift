// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Protocol 8 multi-stream actions, Chromecast target recovery, receiver HUD
/// control, and still-picture wake-lock timer extracted from `ScreenSessionManager`.
package extension ScreenSessionManager {

    // MARK: - Protocol 8 Multi-Stream & Display Management (`D-106`)

    /// Opens or joins a stream using Protocol 8 multi-stream (`watchTogether` / `ownVirtualScreen`)
    /// or takes over via legacy `POST /api/screen`.
    @discardableResult
    func joinMultiStream(mode: MultiStreamJoinMode, appId: String?, on pcId: String) async -> ScreenStateResponse {
        switch mode {
        case .takeOver:
            if let appId {
                await pressAppTile(appId: appId, on: pcId, cardStaysInView: false)
                return snapshots[pcId]?.state ?? ScreenStateResponse()
            }
            await showHere(on: pcId)
            return snapshots[pcId]?.state ?? ScreenStateResponse()
        case let .watchTogether(displayId):
            let source = CreateStreamRequestDto.DisplaySourceBody(
                mode: "attach",
                displayId: displayId.isEmpty ? nil : displayId
            )
            return await createMultiStream(displaySource: source, appId: appId, on: pcId)
        case .ownVirtualScreen:
            let source = CreateStreamRequestDto.DisplaySourceBody(mode: "create_virtual")
            return await createMultiStream(displaySource: source, appId: appId, on: pcId)
        }
    }

    /// Switches the active Protocol 8 stream to another host display via `PATCH /api/screen/streams/{id}`.
    @discardableResult
    func switchMultiStreamDisplay(_ displayId: String, on pcId: String) async -> ScreenStateResponse {
        guard wifi.speaksProtocol8(for: pcId),
              let streamId = snapshots[pcId]?.state?.myStreamId else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let request = PatchStreamRequestDto(displayId: displayId)
        let ack = await wifi.patchScreenStream(
            for: pcId,
            streamId: streamId,
            request: request,
            acceptLanguage: acceptLanguage
        )
        return await refreshAfterMultiStreamAction(ack, on: pcId)
    }

    /// Updates a viewer's input policy (`Interactive` / `Gamepad only` / `View only`) on a v8 host.
    @discardableResult
    func updateStreamInputPolicy(
        _ policy: StreamInputPolicyDto,
        streamId: String,
        on pcId: String
    ) async -> ScreenStateResponse {
        guard wifi.speaksProtocol8(for: pcId) else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let ack = await wifi.updateStreamInputPolicy(for: pcId, streamId: streamId, policy: policy)
        return await refreshAfterMultiStreamAction(ack, on: pcId)
    }

    /// Admin kick or clean stream leave via `DELETE /api/screen/streams/{id}`.
    @discardableResult
    func stopPeerStream(_ streamId: String, stopApp: Bool = false, on pcId: String) async -> ScreenStateResponse {
        guard wifi.speaksProtocol8(for: pcId) else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let ack = await wifi.deleteScreenStream(
            for: pcId,
            streamId: streamId,
            stopApp: stopApp,
            acceptLanguage: acceptLanguage
        )
        return await refreshAfterMultiStreamAction(ack, on: pcId)
    }

    /// Toggles admin panic mute for all guest viewers (`POST /api/screen/roster/panic-mute`).
    @discardableResult
    func setRosterPanicMute(_ muted: Bool, on pcId: String) async -> ScreenStateResponse {
        guard wifi.speaksProtocol8(for: pcId) else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let ack = await wifi.setRosterPanicMute(for: pcId, muted: muted)
        return await refreshAfterMultiStreamAction(ack, on: pcId)
    }

    /// Refreshes host display list (`GET /api/screen/displays`) for the display switcher.
    @discardableResult
    func refreshDisplays(for pcId: String) async -> ScreenDisplaysResponseDto {
        let response = await wifi.fetchScreenDisplays(for: pcId)
        if response.httpStatus == 200 {
            updateSnapshot(for: pcId) { snap in
                var nextState = snap.state ?? ScreenStateResponse()
                nextState.displays = response.displays
                snap.state = nextState
            }
        }
        return response
    }

    // MARK: - Chromecast Destination & Receiver Overlay (`D-107`)

    func setPreferredDestination(_ target: String, on pcId: String) {
        preferredDestinationByPc[pcId] = target
    }

    func audioPlayerHealth(for pcId: String) -> AudioHealthMetrics {
        mediaClients[pcId]?.audioPlayer.healthSnapshot() ?? .idle
    }

    @discardableResult
    func setCastOverlayMode(_ mode: CastOverlayMode, on pcId: String) async -> Bool {
        castOverlayModeByPc[pcId] = mode
        return await wifi.setCastOverlayMode(mode, on: pcId)
    }

    // MARK: - Internal Helpers

    internal func leaveCurrentStreamV8IfActive(on pcId: String) async -> Bool {
        guard wifi.speaksProtocol8(for: pcId),
              let streamId = snapshots[pcId]?.state?.myStreamId,
              !streamId.isEmpty else { return false }
        let response = await stopPeerStream(streamId, stopApp: false, on: pcId)
        return response.httpStatus == 200
    }

    internal func handleWriteError(
        _ response: ScreenStateResponse,
        for pcId: String,
        requestedTargetId: String?,
        requestedTargetName: String?
    ) {
        if response.error == ProtocolConstants.screenErrorNothingPlayable {
            emitEvent(.nothingPlayable(pcId: pcId))
        } else if response.error == ProtocolConstants.screenErrorUnknownTarget || response.httpStatus == 404 {
            let deadId = requestedTargetId ?? ""
            if !deadId.isEmpty {
                updateSnapshot(for: pcId) { snap in
                    snap.targets.targets.removeAll { $0.id == deadId }
                }
                if preferredDestinationByPc[pcId] == deadId {
                    preferredDestinationByPc[pcId] = "self"
                }
                Task { [weak self] in
                    guard let self else { return }
                    let refreshed = await wifi.fetchScreenTargets(for: pcId)
                    updateSnapshot(for: pcId) { $0.targets = refreshed }
                }
            }
            emitEvent(.castTargetGone(pcId: pcId, targetId: deadId, targetName: requestedTargetName))
        }
    }

    private func refreshAfterMultiStreamAction(
        _ ack: MultiStreamActionResponseDto,
        on pcId: String
    ) async -> ScreenStateResponse {
        if ack.isSuccess {
            return await refreshScreenState(for: pcId)
        }
        return makeErrorScreenResponse(from: ack)
    }

    private func makeErrorScreenResponse(from ack: MultiStreamActionResponseDto) -> ScreenStateResponse {
        var err = ScreenStateResponse()
        err.httpStatus = ack.httpStatus
        err.reachable = ack.reachable
        err.error = ack.error
        err.code = ack.code
        return err
    }

    private func createMultiStream(
        displaySource: CreateStreamRequestDto.DisplaySourceBody,
        appId: String?,
        on pcId: String
    ) async -> ScreenStateResponse {
        bumpStateGeneration(for: pcId)
        let quick = resolvedSettingsForStream?(pcId, appId) ?? quickSettingsForPc(pcId)
        teardownMediaClient(for: pcId)
        let preparedClient = prepareMediaClient(for: pcId)
        let viewerDesc = preparedClient?.makeViewerDescription(
            display: displayMetrics,
            link: currentLinkKind(),
            quickSettings: quick
        )
        let wireQuick = ScreenQuickSettingsWireDto(
            resolved: quick,
            displayWidth: displayMetrics.widthPx,
            displayHeight: displayMetrics.heightPx,
            includeAutoResets: false
        )
        let request = CreateStreamRequestDto(
            app: appId,
            displaySource: displaySource,
            audio: CreateStreamRequestDto.AudioBody(route: StreamAudioRouteV8.withStream.rawValue),
            viewer: viewerDesc,
            quickSettings: wireQuick
        )
        let ack = await wifi.createScreenStream(for: pcId, request: request, acceptLanguage: acceptLanguage)
        guard ack.isSuccess else {
            preparedClient?.stopAsync()
            return makeErrorScreenResponse(from: ack)
        }
        if let preparedClient {
            mediaClients[pcId] = preparedClient
        }
        let refreshed = await refreshScreenState(for: pcId)
        let bound = autoBindUnboundControllers(pcId)
        emitEvent(.openPictureSurface(pcId: pcId))
        if !bound.isEmpty {
            let pcName = wifi.knownServer(pcId)?.name ?? pcId
            emitEvent(.controllersAutoBound(pcId: pcId, pcName: pcName, slotIds: bound))
        }
        return refreshed
    }

    // MARK: - Still-picture 10-min wake-lock watcher & 2 Hz telemetry timer

    internal func startStillPictureWatch() {
        stillPictureTask?.cancel()
        lastPictureFrameTime = now()
        pictureHoldingScreenAwake = true
        startTelemetryTimerIfNeeded()
        stillPictureTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self else { return }
                guard let pcId = activePicturePcId, let client = mediaClients[pcId] else {
                    pictureHoldingScreenAwake = false
                    return
                }
                let posted = client.frameMailbox.framesPosted
                if posted != lastPictureFrameCount {
                    lastPictureFrameCount = posted
                    lastPictureFrameTime = now()
                    if !pictureHoldingScreenAwake {
                        pictureHoldingScreenAwake = true
                    }
                } else if now().timeIntervalSince(lastPictureFrameTime) >= Self.stillPictureLapseSeconds {
                    if pictureHoldingScreenAwake {
                        pictureHoldingScreenAwake = false
                    }
                }
            }
        }
    }

    internal func stopStillPictureWatch() {
        stillPictureTask?.cancel()
        stillPictureTask = nil
        pictureHoldingScreenAwake = false
        resetOverlayState()
        stopTelemetryTimerIfIdle()
    }

    internal func applyServerState(_ response: ScreenStateResponse, for pcId: String) {
        let previousEpoch = snapshots[pcId]?.lastReportedEndedEpoch ?? 0
        updateSnapshot(for: pcId) { snap in
            snap.state = response
            let stillClosing = Set(response.apps.filter(\.closing).map(\.id))
            snap.closingAppIds = snap.closingAppIds.intersection(stillClosing)
            if let stuckId = snap.stillRunningAppId {
                let appStillRunning = response.apps.first(where: { $0.id == stuckId })?.running == true
                if !appStillRunning {
                    snap.stillRunningAppId = nil
                    snap.stillRunningAppName = nil
                    snap.stillRunningNoticeUntil = nil
                }
            }
            if let timedOutApp = response.apps.first(where: { $0.running && $0.isStillRunning && $0.id != ScreenDecisions.desktopAppId }) {
                snap.stillRunningAppId = timedOutApp.id
                snap.stillRunningAppName = timedOutApp.name
            }
        }
        syncMediaLane(response, for: pcId)
        emitSoundEndedIfNeeded(response, for: pcId, previousEpoch: previousEpoch)
        syncNowPlaying()
    }
}
