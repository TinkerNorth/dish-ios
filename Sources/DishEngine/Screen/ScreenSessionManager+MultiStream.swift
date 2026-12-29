// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Protocol 8 multi-stream actions, Chromecast target recovery, receiver HUD
/// control, and still-picture wake-lock timer extracted from `ScreenSessionManager`.
package extension ScreenSessionManager {

    // MARK: - Protocol 8 Multi-Stream & Display Management (`D-106`)

    /// Opens or joins a stream using Protocol 8 multi-stream (`watchTogether`,
    /// `unusedPhysicalDisplay`, `ownVirtualScreen`, or v8 `takeOver`).
    @discardableResult
    func joinMultiStream(mode: MultiStreamJoinMode, appId: String?, on pcId: String) async -> ScreenStateResponse {
        switch mode {
        case .takeOver:
            if restGateway.speaksProtocol8(for: pcId) {
                return await createMultiStream(displaySource: nil, appId: appId, takeOver: true, on: pcId)
            }
            if let appId {
                await pressAppTile(appId: appId, on: pcId, cardStaysInView: false)
                return snapshots[pcId]?.state ?? ScreenStateResponse()
            }
            await showHere(on: pcId)
            return snapshots[pcId]?.state ?? ScreenStateResponse()
        case let .watchTogether(displayId):
            let resolvedId = displayId.isEmpty ? nil : displayId
            let source = CreateStreamRequestDto.DisplaySourceBody(mode: "attach", displayId: resolvedId)
            return await createMultiStream(displaySource: source, appId: nil, takeOver: false, on: pcId)
        case let .unusedPhysicalDisplay(displayId):
            let source = CreateStreamRequestDto.DisplaySourceBody(mode: "attach", displayId: displayId)
            return await createMultiStream(displaySource: source, appId: appId, takeOver: false, on: pcId)
        case .ownVirtualScreen:
            let quick = resolvedSettingsForStream?(pcId, appId) ?? quickSettingsForPc(pcId)
            let dims = quick.resolution.dimensions ?? (width: displayMetrics.widthPx, height: displayMetrics.heightPx)
            let hz = quick.frameRate.fps ?? displayMetrics.maxFps
            let hdr10 = quick.hdr == .on || (quick.hdr == .auto && displayMetrics.supportsHdr10Display)
            let source = CreateStreamRequestDto.DisplaySourceBody(
                mode: "create_virtual",
                width: dims.width > 0 ? dims.width : nil,
                height: dims.height > 0 ? dims.height : nil,
                refreshHz: hz > 0 ? hz : nil,
                hdr10: hdr10
            )
            return await createMultiStream(displaySource: source, appId: appId, takeOver: false, on: pcId)
        }
    }

    /// Switches the active Protocol 8 stream to another host display via `PATCH /api/screen/streams/{id}`.
    @discardableResult
    func switchMultiStreamDisplay(_ displayId: String, on pcId: String) async -> ScreenStateResponse {
        guard restGateway.speaksProtocol8(for: pcId),
              let streamId = snapshots[pcId]?.state?.myStreamId else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let request = PatchStreamRequestDto(displayId: displayId)
        let ack = await restGateway.patchScreenStream(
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
        guard restGateway.speaksProtocol8(for: pcId) else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let ack = await restGateway.updateStreamInputPolicy(for: pcId, streamId: streamId, policy: policy)
        return await refreshAfterMultiStreamAction(ack, on: pcId)
    }

    /// Admin kick or clean stream leave via `DELETE /api/screen/streams/{id}`.
    @discardableResult
    func stopPeerStream(_ streamId: String, stopApp: Bool = false, on pcId: String) async -> ScreenStateResponse {
        guard restGateway.speaksProtocol8(for: pcId) else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let ack = await restGateway.deleteScreenStream(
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
        guard restGateway.speaksProtocol8(for: pcId) else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let ack = await restGateway.setRosterPanicMute(for: pcId, muted: muted)
        return await refreshAfterMultiStreamAction(ack, on: pcId)
    }

    /// Refreshes host display list (`GET /api/screen/displays`) for the display switcher
    /// and Multi-Stream Join UI (`MS-IOS-02`, `MS-IOS-07`).
    @discardableResult
    func refreshDisplays(for pcId: String) async -> ScreenDisplaysResponseDto {
        let response = await restGateway.fetchScreenDisplays(for: pcId)
        if response.httpStatus == 200 {
            updateSnapshot(for: pcId) { snap in
                var nextState = snap.state ?? ScreenStateResponse()
                nextState.displays = response.displays
                nextState.virtualDisplayDriver = response.virtualDisplayDriverInfo
                if var meta = nextState.multiStream {
                    meta.maxVirtualDisplays = response.maxVirtualDisplays
                    meta.activeVirtualDisplays = response.activeVirtualDisplays
                    meta.canStartSeparateScreen = response.canStartSeparateScreen ?? meta.canStartSeparateScreen
                    meta.canCreateVirtualDisplay = response.canCreateVirtualDisplay ?? meta.canCreateVirtualDisplay
                    meta.hasUnusedPhysicalDisplay = response.hasUnusedPhysicalDisplay ?? meta.hasUnusedPhysicalDisplay
                    meta.separateScreenReason = response.separateScreenReason ?? meta.separateScreenReason
                    meta.virtualDisplayUnavailableReason = response.virtualDisplayUnavailableReason
                        ?? meta.virtualDisplayUnavailableReason
                    meta.displays = response.displays
                    nextState.multiStream = meta
                }
                snap.state = nextState
            }
            let displayInfos = response.displays.map {
                ScreenDisplayInfo(id: $0.id, label: $0.name, isVirtual: $0.isVirtual, attachCount: $0.attachCount)
            }
            let drv = response.virtualDisplayDriverInfo
            let driverInfo = VirtualDisplayDriverInfo(
                installed: drv?.installed ?? false,
                version: drv?.version,
                bundledVersion: drv?.bundledVersion,
                versionState: drv?.versionState.rawValue,
                maxDisplays: drv?.maxDisplays ?? response.maxVirtualDisplays
            )
            _ = applySessionEvent(
                .displaysRefreshed(
                    displays: displayInfos,
                    driver: driverInfo,
                    maxVirtualDisplays: response.maxVirtualDisplays,
                    activeVirtualDisplays: response.activeVirtualDisplays
                ),
                for: pcId
            )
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
        return await restGateway.setCastOverlayMode(mode, on: pcId)
    }

    // MARK: - Internal Helpers

    internal func leaveCurrentStreamV8IfActive(on pcId: String) async -> Bool {
        guard restGateway.speaksProtocol8(for: pcId),
              let streamId = activeV8StreamId(for: pcId) else { return false }
        _ = applySessionEvent(.leaveRequested(keepSoundAlone: false), for: pcId)
        activeV8StreamIds.removeValue(forKey: pcId)
        let response = await stopPeerStream(streamId, stopApp: false, on: pcId)
        teardownMediaClient(for: pcId)
        if activePicturePcId == pcId {
            closeActivePicture(pcId: pcId)
        }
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
                    let refreshed = await restGateway.fetchScreenTargets(for: pcId)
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

    internal func makeErrorScreenResponse(from ack: MultiStreamActionResponseDto) -> ScreenStateResponse {
        var err = ScreenStateResponse()
        err.httpStatus = ack.httpStatus
        err.reachable = ack.reachable
        err.error = ack.error
        err.code = ack.code
        return err
    }

    private func createMultiStream(
        displaySource: CreateStreamRequestDto.DisplaySourceBody?,
        appId: String?,
        takeOver: Bool,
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
            takeOver: takeOver ? true : nil,
            app: appId,
            displaySource: displaySource,
            audio: CreateStreamRequestDto.AudioBody(route: StreamAudioRouteV8.withStream.rawValue),
            viewer: viewerDesc,
            quickSettings: wireQuick
        )
        let ack = await restGateway.createScreenStream(for: pcId, request: request, acceptLanguage: acceptLanguage)
        guard ack.isSuccess else {
            preparedClient?.stopAsync()
            recordMultiStreamHttpFailure(ack, operation: .createStream, on: pcId)
            return makeErrorScreenResponse(from: ack)
        }
        return await finalizeCreatedMultiStream(ack, preparedClient: preparedClient, on: pcId)
    }

    private func recordMultiStreamHttpFailure(
        _ ack: MultiStreamActionResponseDto,
        operation: ScreenHttpOperation,
        on pcId: String
    ) {
        let code = ack.code ?? ack.error ?? "MULTI_STREAM_FAILED"
        let payload = ScreenHttpErrorPayload(
            operation: operation,
            status: ack.httpStatus,
            code: code,
            error: ack.error ?? "",
            fallbackAttachDisplayId: ack.fallbackAttachDisplayId,
            maxVirtualDisplays: ack.maxVirtualDisplays,
            installedVersion: ack.installedVersion,
            bundledVersion: ack.bundledVersion
        )
        _ = applySessionEvent(.httpError(payload), for: pcId)
        emitEvent(.multiStreamFailed(
            pcId: pcId,
            code: code,
            fallbackDisplayId: ack.fallbackAttachDisplayId,
            maxVirtualDisplays: ack.maxVirtualDisplays
        ))
    }

    private func finalizeCreatedMultiStream(
        _ ack: MultiStreamActionResponseDto,
        preparedClient: ScreenMediaClient?,
        on pcId: String
    ) async -> ScreenStateResponse {
        if let preparedClient {
            mediaClients[pcId] = preparedClient
        }
        if let streamId = ack.streamId, !streamId.isEmpty {
            activeV8StreamIds[pcId] = streamId
        }
        activeAudioRouteByPc[pcId] = ack.streamEntry?.audioRoute ?? .withStream
        if let source = ack.streamEntry?.audioSource {
            activeAudioSourceByPc[pcId] = source
        }
        if let offer = ack.toScreenStreamDto() {
            recordCreatedOfferInReducer(ack: ack, offer: offer, on: pcId)
            if activePicturePcId != pcId {
                activePicturePcId = pcId
                resetOverlayState()
                startStillPictureWatch()
            }
            let audioEnabled = (ack.audioChannels ?? ack.streamEntry?.audioChannels ?? 0) > 0
            if audioEnabled {
                activeSoundPcId = pcId
            }
            openMediaLane(stream: offer, videoHere: true, audioEnabled: audioEnabled, for: pcId)
        }
        let refreshed = await refreshScreenState(for: pcId)
        let bound = autoBindUnboundControllers(pcId)
        emitEvent(.openPictureSurface(pcId: pcId))
        if !bound.isEmpty {
            let pcName = restGateway.linkInfo(for: pcId).pcName
            emitEvent(.controllersAutoBound(pcId: pcId, pcName: pcName, slotIds: bound))
        }
        return refreshed
    }

    private func recordCreatedOfferInReducer(
        ack: MultiStreamActionResponseDto,
        offer: ScreenStreamDto,
        on pcId: String
    ) {
        let route = ScreenAudioRouteV8(rawValue: (ack.streamEntry?.audioRoute ?? .withStream).rawValue) ?? .withStream
        let offerInfo = ScreenStreamOfferInfo(
            streamId: ack.streamId ?? String(offer.id),
            numericStreamId: offer.id,
            port: offer.port,
            salt: offer.salt,
            viewerTag: offer.viewerTag,
            aead: offer.aead,
            audioChannels: offer.audio?.channels ?? 0,
            capturedChannels: offer.audio?.capturedChannels
        )
        _ = applySessionEvent(
            .http201StreamCreated(
                offer: offerInfo,
                displayId: ack.displayId ?? ack.streamEntry?.displayId,
                audioRoute: route
            ),
            for: pcId
        )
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
        if let selfEntry = response.roster.first(where: \.isSelf) {
            if let route = selfEntry.audioRoute {
                activeAudioRouteByPc[pcId] = route
            }
            if let source = selfEntry.audioSource {
                activeAudioSourceByPc[pcId] = source
            }
        }
        syncReducerWithServerState(response, for: pcId)
        syncMediaLane(response, for: pcId)
        emitSoundEndedIfNeeded(response, for: pcId, previousEpoch: previousEpoch)
        syncNowPlaying()
    }
}
