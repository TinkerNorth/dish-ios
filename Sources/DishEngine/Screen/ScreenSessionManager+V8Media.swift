// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Protocol 8 zero-RTT media lane ownership, Guest `GET /api/screen` survival,
/// `GET /api/screen/streams` roster refresh, live `PATCH /api/screen/streams/{id}`,
/// and background `DELETE /api/screen/streams/{id}?stopApp=false` (`MS-IOS-01`,
/// `MS-IOS-07`, `MS-IOS-08`, `ERR-WIRE-02`, `ERR-WIRE-09`).
package extension ScreenSessionManager {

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
        if response.myStreamId == v8Id {
            return true
        }
        if response.roster.contains(where: { $0.streamId == v8Id || $0.isSelf }) {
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
        guard wifi.speaksProtocol8(for: pcId) else { return ScreenStreamsRosterResponseDto() }
        let response = await wifi.fetchScreenStreams(for: pcId)
        if response.httpStatus == 200 {
            let meta = response.multiStream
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
        guard wifi.speaksProtocol8(for: pcId),
              let streamId = activeV8StreamId(for: pcId) else { return ScreenStateResponse() }
        bumpStateGeneration(for: pcId)
        let request = PatchStreamRequestDto(audioRoute: route, soundStrategy: soundStrategy)
        let ack = await wifi.patchScreenStream(
            for: pcId,
            streamId: streamId,
            request: request,
            acceptLanguage: acceptLanguage
        )
        if ack.isSuccess {
            let wantsAudio = route == .withStream || route == .deviceOnly || route == .both
            if let rotated = ack.toScreenStreamDto() {
                openMediaLane(stream: rotated, videoHere: activePicturePcId == pcId, audioEnabled: wantsAudio, for: pcId)
            }
            return await refreshScreenState(for: pcId)
        }
        return makeErrorScreenResponse(from: ack)
    }

    /// Applies live D-103 stream settings over Protocol 8 `PATCH /api/screen/streams/{id}`,
    /// adopting rotated `fastPath == 3` media credentials immediately (`ERR-WIRE-02`).
    internal func applyLiveQuickSettingsV8(
        _ resolved: StreamQuickSettings,
        fastPath: StreamReconfigureFastPath,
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
        let ack = await wifi.patchScreenStream(
            for: pcId,
            streamId: streamId,
            request: request,
            acceptLanguage: acceptLanguage
        )
        guard ack.isSuccess else {
            return makeErrorScreenResponse(from: ack)
        }
        if ack.fastPath == 3, let rotated = ack.toScreenStreamDto() {
            activeV8StreamIds[pcId] = ack.streamId ?? String(rotated.id)
            openMediaLane(
                stream: rotated,
                videoHere: activePicturePcId == pcId,
                audioEnabled: (ack.audioChannels ?? 0) > 0 || activeSoundPcId == pcId,
                for: pcId
            )
        } else if let client = mediaClients[pcId], let channels = ack.audioChannels, channels > 0 {
            client.audioPlayer.startAsync(channels: channels, enableHardwareOutput: enableAudioHardware)
        }
        return await refreshScreenState(for: pcId)
    }

    internal func activeV8StreamId(for pcId: String) -> String? {
        if let active = activeV8StreamIds[pcId], !active.isEmpty {
            return active
        }
        if let myId = snapshots[pcId]?.state?.myStreamId, !myId.isEmpty {
            return myId
        }
        return nil
    }

    /// Background teardown for active Protocol 8 streams (`MS-IOS-08`): queues
    /// `DELETE /api/screen/streams/{id}?stopApp=false` ahead of `DELETE /api/connections/{id}`.
    internal func stopPictureForBackgroundV8(on pcId: String) -> Bool {
        guard wifi.speaksProtocol8(for: pcId),
              let streamId = activeV8StreamId(for: pcId) else { return false }
        activeV8StreamIds.removeValue(forKey: pcId)
        closeActivePicture(pcId: pcId)
        teardownMediaClient(for: pcId)
        if activeSoundPcId == pcId {
            activeSoundPcId = nil
        }
        wifi.sendScreenStreamDeleteBeforeClose(for: pcId, streamId: streamId, acceptLanguage: acceptLanguage)
        return true
    }

    internal func handleMediaStreamEnded(reason: ScreenEndReason, for pcId: String) {
        if reason == .adminStopped {
            activeV8StreamIds.removeValue(forKey: pcId)
            teardownMediaClient(for: pcId)
            if activePicturePcId == pcId {
                closeActivePicture(pcId: pcId)
            }
            if activeSoundPcId == pcId {
                activeSoundPcId = nil
            }
            let pcName = wifi.knownServer(pcId)?.name ?? pcId
            emitEvent(.soundEnded(pcId: pcId, pcName: pcName, reason: .adminStopped))
            syncNowPlaying()
            return
        }
        scheduleRefresh(for: pcId)
    }
}
