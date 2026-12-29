// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Protocol 8 zero-RTT media lane ownership, Guest `GET /api/screen` survival,
/// `GET /api/screen/streams` roster refresh, live `PATCH /api/screen/streams/{id}`,
/// `ScreenSessionReducer` state transitions (`M1`), and background teardown
/// (`MS-IOS-01`, `MS-IOS-07`, `MS-IOS-08`, `ERR-WIRE-02`, `ERR-WIRE-09`).
package extension ScreenSessionManager {

    @discardableResult
    internal func applySessionEvent(_ event: ScreenSessionEvent, for pcId: String) -> [ScreenSessionEffect] {
        var current = pcSessionStates[pcId] ?? ScreenPcState(
            speaksProtocol8: restGateway.speaksProtocol8(for: pcId),
            screenGranted: restGateway.linkInfo(for: pcId).screenGranted
        )
        current.speaksProtocol8 = restGateway.speaksProtocol8(for: pcId)
        let result = reduceScreenSession(current, event)
        if pcSessionStates[pcId] != result.state {
            pcSessionStates[pcId] = result.state
        }
        return result.effects
    }

    func clearMultiStreamConflict(for pcId: String) {
        guard var current = pcSessionStates[pcId], current.joinConflict != nil else { return }
        current.joinConflict = nil
        pcSessionStates[pcId] = current
    }

    internal func syncReducerWithServerState(_ response: ScreenStateResponse, for pcId: String) {
        let meta = response.multiStream
        let displays = response.displays.map {
            ScreenDisplayInfo(id: $0.id, label: $0.name, isVirtual: $0.isVirtual, attachCount: $0.attachCount)
        }
        let sessions = (meta?.sessions ?? []).map {
            ScreenSessionSummaryInfo(
                displayId: $0.displayId,
                viewerCount: $0.viewerCount,
                isOwn: $0.isOwn,
                activeAppId: $0.appId,
                activeAppName: $0.appName
            )
        }
        let snap = ScreenPcSnapshot(
            videoPlacement: response.video.placement,
            activeViewerCount: meta?.activeViewerCount ?? 0,
            activeVideoStreams: meta?.activeVideoStreams ?? 0,
            otherActiveVideoStreams: meta?.otherActiveVideoStreams ?? 0,
            canCreateVirtualDisplay: meta?.canCreateVirtualDisplay,
            canStartSeparateScreen: meta?.canStartSeparateScreen,
            separateScreenReason: meta?.separateScreenReason,
            virtualDisplayUnavailableReason: meta?.virtualDisplayUnavailableReason,
            maxVirtualDisplays: meta?.maxVirtualDisplays ?? 0,
            activeVirtualDisplays: meta?.activeVirtualDisplays ?? 0,
            selfStreamId: response.myStreamId,
            selfDisplayId: response.roster.first(where: \.isSelf)?.displayId,
            rosterCount: response.roster.count,
            hasOtherRosterMember: response.roster.contains { !$0.isSelf },
            displays: displays,
            sessions: sessions
        )
        _ = applySessionEvent(.serverStateRefreshed(snap), for: pcId)
    }

    internal func openMediaLane(
        stream: ScreenStreamDto,
        videoHere: Bool,
        audioEnabled: Bool,
        for pcId: String
    ) {
        guard let conn = wifi.get(pcId) else { return }
        let hostIP = conn.server.ip
        let client = mediaClients[pcId] ?? prepareMediaClient(for: pcId)
        guard let client else { return }
        mediaClients[pcId] = client
        let opened = client.openStreamAsync(
            hostIP: hostIP,
            stream: stream,
            videoEnabled: videoHere,
            audioEnabled: audioEnabled,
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

    /// True when this device owns an active v8 stream opened from HTTP 201 and
    /// a Guest-scoped `GET /api/screen` omits `stream` / sets `video.on == "none"`
    /// while the stream is still live on the host (`MS-IOS-01`).
    internal func shouldPreserveV8MediaLane(
        _ response: ScreenStateResponse,
        for pcId: String
    ) -> Bool {
        guard let v8Id = activeV8StreamIds[pcId],
              !v8Id.isEmpty,
              mediaClients[pcId] != nil else { return false }
        if response.ended?.parsedReason == .adminStopped || response.ended?.parsedReason == .stopped {
            return false
        }
        if case let .v8(ownedId, _, _, _) = pcSessionStates[pcId]?.ownership, ownedId == v8Id {
            return true
        }
        if response.myStreamId == v8Id || response.roster.contains(where: { $0.streamId == v8Id || $0.isSelf }) {
            return true
        }
        if let meta = response.multiStream,
           (meta.activeVideoStreams ?? 0) > 0 || (meta.activeStreamCount ?? 0) > 0
        {
            return true
        }
        return response.displays.contains { $0.attachCount > 0 }
    }

    /// Refreshes active stream roster via `GET /api/screen/streams` (`ERR-WIRE-09`).
    @discardableResult
    func refreshStreamsRoster(for pcId: String) async -> ScreenStreamsRosterResponseDto {
        guard restGateway.speaksProtocol8(for: pcId) else { return ScreenStreamsRosterResponseDto() }
        let response = await restGateway.fetchScreenStreams(for: pcId)
        if response.httpStatus == 200 {
            let meta = response.multiStream
            if let selfEntry = meta.streams.first(where: \.isSelf) {
                if let route = selfEntry.audioRoute {
                    activeAudioRouteByPc[pcId] = route
                }
                if let source = selfEntry.audioSource {
                    activeAudioSourceByPc[pcId] = source
                }
            }
            updateSnapshot(for: pcId) { snap in
                var nextState = snap.state ?? ScreenStateResponse()
                nextState.multiStream = meta
                if !meta.displays.isEmpty {
                    nextState.displays = meta.displays
                }
                nextState.roster = meta.streams
                if let activeId = activeV8StreamIds[pcId] {
                    nextState.myStreamId = activeId
                }
                snap.state = nextState
            }
        }
        return response
    }

    /// Sends a Protocol 8 sparse audio route delta (`PATCH /api/screen/streams/{id}`)
    /// for full 4-mode `D-110` routing (`with_stream | both | pc_only | off`).
    @discardableResult
    func patchV8AudioRoute(
        _ route: StreamAudioRouteV8,
        soundStrategy: String? = nil,
        on pcId: String
    ) async -> ScreenStateResponse {
        guard restGateway.speaksProtocol8(for: pcId),
              let streamId = activeV8StreamId(for: pcId) else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let previousRoute = activeAudioRouteByPc[pcId]
        activeAudioRouteByPc[pcId] = route
        let request = PatchStreamRequestDto(audioRoute: route, soundStrategy: soundStrategy)
        let ack = await restGateway.patchScreenStream(
            for: pcId,
            streamId: streamId,
            request: request,
            acceptLanguage: acceptLanguage
        )
        if ack.isSuccess {
            let confirmedRoute = ack.streamEntry?.audioRoute ?? route
            activeAudioRouteByPc[pcId] = confirmedRoute
            let reducerRoute = ScreenAudioRouteV8(rawValue: confirmedRoute.rawValue)
            _ = applySessionEvent(
                .httpPatchSucceeded(streamId: ack.streamId, displayId: ack.displayId, audioRoute: reducerRoute),
                for: pcId
            )
            let wantsAudio = confirmedRoute == .withStream || confirmedRoute == .deviceOnly || confirmedRoute == .both
            if let rotated = ack.toScreenStreamDto() {
                openMediaLane(stream: rotated, videoHere: activePicturePcId == pcId, audioEnabled: wantsAudio, for: pcId)
            } else if let client = mediaClients[pcId] {
                let channels = ack.audioChannels ?? ack.streamEntry?.audioChannels ?? AudioRingBuffer.channels
                client.updateAudioChannelsAsync(channels, audioEnabled: wantsAudio)
            }
            return await refreshScreenState(for: pcId)
        }
        activeAudioRouteByPc[pcId] = previousRoute
        return makeErrorScreenResponse(from: ack)
    }

    /// Sends a Protocol 8 sparse audio capture source delta (`PATCH /api/screen/streams/{id}`)
    /// (`system_default | app_process | exclude_voice`, `M5`).
    @discardableResult
    func patchV8AudioSource(_ source: ScreenAudioSourceV8, on pcId: String) async -> ScreenStateResponse {
        guard restGateway.speaksProtocol8(for: pcId),
              let streamId = activeV8StreamId(for: pcId) else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let previousSource = activeAudioSourceByPc[pcId]
        activeAudioSourceByPc[pcId] = source
        let ack = await restGateway.patchScreenStream(
            for: pcId,
            streamId: streamId,
            request: PatchStreamRequestDto(audioSource: source),
            acceptLanguage: acceptLanguage
        )
        if ack.isSuccess {
            activeAudioSourceByPc[pcId] = ack.streamEntry?.audioSource ?? source
            return await refreshScreenState(for: pcId)
        }
        activeAudioSourceByPc[pcId] = previousSource
        return makeErrorScreenResponse(from: ack)
    }

    /// Applies live D-103 stream settings over Protocol 8 `PATCH /api/screen/streams/{id}`,
    /// adopting rotated `fastPath == 3` media credentials immediately (`ERR-WIRE-02`) and
    /// routing non-rotated channel switches strictly through `MediaReceiveRunner` (`B3`).
    internal func applyLiveQuickSettingsV8(
        _ resolved: StreamQuickSettings,
        fastPath _: StreamReconfigureFastPath,
        streamId: String,
        on pcId: String
    ) async -> ScreenStateResponse {
        let wireQuick = ScreenQuickSettingsWireDto(
            resolved: resolved,
            displayWidth: displayMetrics.widthPx,
            displayHeight: displayMetrics.heightPx,
            includeAutoResets: true
        )
        let request = PatchStreamRequestDto(
            sessionMode: resolved.sessionMode.rawValue,
            quickSettings: wireQuick
        )
        let ack = await restGateway.patchScreenStream(
            for: pcId,
            streamId: streamId,
            request: request,
            acceptLanguage: acceptLanguage
        )
        guard ack.isSuccess else {
            return makeErrorScreenResponse(from: ack)
        }
        let channels = ack.audioChannels ?? ack.streamEntry?.audioChannels
        if ack.fastPath == 3, let rotated = ack.toScreenStreamDto() {
            activeV8StreamIds[pcId] = ack.streamId ?? String(rotated.id)
            openMediaLane(
                stream: rotated,
                videoHere: activePicturePcId == pcId,
                audioEnabled: (channels ?? 0) > 0 || activeSoundPcId == pcId,
                for: pcId
            )
        } else if let client = mediaClients[pcId], let channels, channels > 0 {
            client.updateAudioChannelsAsync(channels, audioEnabled: true)
        }
        return await refreshScreenState(for: pcId)
    }

    internal func activeV8StreamId(for pcId: String) -> String? {
        if let active = activeV8StreamIds[pcId], !active.isEmpty {
            return active
        }
        if let state = snapshots[pcId]?.state,
           state.multiStream != nil || !state.roster.isEmpty,
           let myId = state.myStreamId,
           !myId.isEmpty
        {
            return myId
        }
        return nil
    }

    /// Background teardown for active Protocol 8 streams (`MS-IOS-08`): queues
    /// `DELETE /api/screen/streams/{id}?stopApp=false` ahead of `DELETE /api/connections/{id}`.
    internal func stopPictureForBackgroundV8(on pcId: String) -> Bool {
        guard restGateway.speaksProtocol8(for: pcId),
              let streamId = activeV8StreamId(for: pcId) else { return false }
        _ = applySessionEvent(.backgrounded, for: pcId)
        activeV8StreamIds.removeValue(forKey: pcId)
        closeActivePicture(pcId: pcId)
        teardownMediaClient(for: pcId)
        if activeSoundPcId == pcId {
            activeSoundPcId = nil
        }
        restGateway.sendScreenStreamDeleteBeforeClose(for: pcId, streamId: streamId, acceptLanguage: acceptLanguage)
        return true
    }

    internal func handleMediaStreamEnded(reason: ScreenEndReason, for pcId: String) {
        let numericId = activeStreamIds[pcId] ?? activeV8StreamIds[pcId].flatMap(UInt32.init) ?? 0
        _ = applySessionEvent(.mediaStreamEnded(numericStreamId: numericId, reason: reason), for: pcId)
        if reason == .adminStopped {
            activeV8StreamIds.removeValue(forKey: pcId)
            teardownMediaClient(for: pcId)
            if activePicturePcId == pcId {
                closeActivePicture(pcId: pcId)
            }
            if activeSoundPcId == pcId {
                activeSoundPcId = nil
            }
            let pcName = restGateway.linkInfo(for: pcId).pcName
            emitEvent(.soundEnded(pcId: pcId, pcName: pcName, reason: .adminStopped))
            syncNowPlaying()
            return
        }
        scheduleRefresh(for: pcId)
    }
}
