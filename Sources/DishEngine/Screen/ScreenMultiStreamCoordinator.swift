// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Single atomic Protocol 8 stream record per PC replacing scattered
/// `activeV8StreamIds`, `activeAudioRouteByPc`, and `activeAudioSourceByPc` maps.
package struct ActiveV8StreamState: Equatable, Sendable {
    package var streamId: String
    package var numericStreamId: UInt32
    package var displayId: String?
    package var details: StreamRosterEntryDto?
    package var audioRoute: StreamAudioRouteV8
    package var audioSource: ScreenAudioSourceV8
    package var audioChannels: Int
    package var capturedChannels: Int?

    package init(
        streamId: String,
        numericStreamId: UInt32 = 0,
        displayId: String? = nil,
        details: StreamRosterEntryDto? = nil,
        audioRoute: StreamAudioRouteV8 = .withStream,
        audioSource: ScreenAudioSourceV8 = .systemDefault,
        audioChannels: Int = 2,
        capturedChannels: Int? = nil
    ) {
        self.streamId = streamId
        self.numericStreamId = numericStreamId
        self.displayId = displayId
        self.details = details
        self.audioRoute = audioRoute
        self.audioSource = audioSource
        self.audioChannels = audioChannels
        self.capturedChannels = capturedChannels
    }
}

/// Owns Protocol 8 multi-stream state (`ActiveV8StreamState`), `pcSessionStates`,
/// and is the SOLE consumer of `reduceScreenSession(_:_:)`, exhaustively
/// interpreting 100% of returned `[ScreenSessionEffect]` (zero discarded effects).
@MainActor
@Observable
package final class ScreenMultiStreamCoordinator {
    package private(set) var pcSessionStates: [String: ScreenPcState] = [:]
    package private(set) var activeV8Streams: [String: ActiveV8StreamState] = [:]

    @ObservationIgnored private let restGateway: any ScreenRestGateway
    @ObservationIgnored private var pendingCreatedOfferByPc: [String: ScreenStreamDto] = [:]

    package init(restGateway: any ScreenRestGateway) {
        self.restGateway = restGateway
    }

    package var activeAudioRouteByPc: [String: StreamAudioRouteV8] {
        activeV8Streams.mapValues(\.audioRoute)
    }

    package var activeAudioSourceByPc: [String: ScreenAudioSourceV8] {
        activeV8Streams.mapValues(\.audioSource)
    }

    package func activeV8Stream(for pcId: String) -> ActiveV8StreamState? {
        activeV8Streams[pcId]
    }

    package func activeV8StreamId(for pcId: String, state: ScreenStateResponse?) -> String? {
        if let active = activeV8Streams[pcId]?.streamId, !active.isEmpty {
            return active
        }
        if let state,
           state.multiStream != nil || !state.roster.isEmpty,
           let myId = state.myStreamId,
           !myId.isEmpty
        {
            return myId
        }
        return nil
    }

    package func recordRotatedV8StreamId(_ streamId: String, numericId: UInt32, for pcId: String) {
        if var existing = activeV8Streams[pcId] {
            existing.streamId = streamId
            existing.numericStreamId = numericId
            activeV8Streams[pcId] = existing
        } else {
            activeV8Streams[pcId] = ActiveV8StreamState(streamId: streamId, numericStreamId: numericId)
        }
    }

    package func removeActiveStream(for pcId: String) {
        activeV8Streams.removeValue(forKey: pcId)
        pendingCreatedOfferByPc.removeValue(forKey: pcId)
    }

    package func resetOwnershipAfterFailedOpen(for pcId: String) {
        removeActiveStream(for: pcId)
        guard var current = pcSessionStates[pcId], current.ownership != .none else { return }
        current.ownership = .none
        pcSessionStates[pcId] = current
    }

    package func takePendingCreatedOffer(for pcId: String) -> ScreenStreamDto? {
        pendingCreatedOfferByPc.removeValue(forKey: pcId)
    }

    package func clearConflict(for pcId: String) {
        guard var current = pcSessionStates[pcId], current.joinConflict != nil else { return }
        current.joinConflict = nil
        pcSessionStates[pcId] = current
    }

    package func syncAudioMetadataFromSelfEntry(_ selfEntry: StreamRosterEntryDto?, for pcId: String) {
        guard let selfEntry else { return }
        if var active = activeV8Streams[pcId] {
            if let route = selfEntry.audioRoute {
                active.audioRoute = route
            }
            if let source = selfEntry.audioSource {
                active.audioSource = source
            }
            active.details = selfEntry
            activeV8Streams[pcId] = active
        } else if !selfEntry.streamId.isEmpty {
            activeV8Streams[pcId] = ActiveV8StreamState(
                streamId: selfEntry.streamId,
                numericStreamId: UInt32(selfEntry.streamId) ?? 0,
                displayId: selfEntry.displayId,
                details: selfEntry,
                audioRoute: selfEntry.audioRoute ?? .withStream,
                audioSource: selfEntry.audioSource ?? .systemDefault,
                audioChannels: selfEntry.audioChannels ?? 2
            )
        }
    }

    package func shouldPreserveV8MediaLane(_ response: ScreenStateResponse, hasClient: Bool, for pcId: String) -> Bool {
        guard let v8Id = activeV8Streams[pcId]?.streamId, !v8Id.isEmpty, hasClient else { return false }
        if response.ended?.parsedReason == .adminStopped || response.ended?.parsedReason == .stopped {
            return false
        }
        if case let .v8(ownedId, _, _, _) = pcSessionStates[pcId]?.ownership, ownedId == v8Id {
            return true
        }
        if response.myStreamId == v8Id || response.roster.contains(where: { $0.streamId == v8Id || $0.isSelf }) {
            return true
        }
        if let meta = response.multiStream, (meta.activeVideoStreams ?? 0) > 0 || (meta.activeStreamCount ?? 0) > 0 {
            return true
        }
        return response.displays.contains { $0.attachCount > 0 }
    }

    /// Sole async entry point for `ScreenSessionReducer`: executes 100% of returned effects.
    package func dispatch(_ event: ScreenSessionEvent, for pcId: String, executor: any ScreenEffectExecuting) async {
        for effect in advanceReducer(event, for: pcId) {
            guard await execute(effect, for: pcId, executor: executor) else { break }
        }
    }

    /// Sole synchronous entry point for non-async lifecycle transitions: executes 100% of effects.
    package func dispatchSync(_ event: ScreenSessionEvent, for pcId: String, executor: any ScreenSyncEffectExecuting) {
        for effect in advanceReducer(event, for: pcId) {
            guard executeSync(effect, for: pcId, executor: executor) else { break }
        }
    }

    private func advanceReducer(_ event: ScreenSessionEvent, for pcId: String) -> [ScreenSessionEffect] {
        var current = pcSessionStates[pcId] ?? ScreenPcState(
            speaksProtocol8: restGateway.speaksProtocol8(for: pcId),
            screenGranted: restGateway.linkInfo(for: pcId).screenGranted
        )
        current.speaksProtocol8 = restGateway.speaksProtocol8(for: pcId)
        let (nextState, effects) = reduceScreenSession(current, event)
        if pcSessionStates[pcId] != nextState {
            pcSessionStates[pcId] = nextState
        }
        return effects
    }

    private func execute(_ effect: ScreenSessionEffect, for pcId: String, executor: any ScreenEffectExecuting) async -> Bool {
        switch effect {
        case let .openMediaLane(offer): return executor.openMediaLane(offer: offer, for: pcId)
        case .openPlaySurface: executor.openPlaySurface(for: pcId)
        case .closePlaySurface: executor.closePlaySurface(for: pcId)
        case .autoBindControllers: executor.autoBindControllers(for: pcId)
        case .teardownMediaLane:
            activeV8Streams.removeValue(forKey: pcId)
            executor.teardownMediaLane(for: pcId)
        case let .deleteV8Stream(streamId, stopApp):
            activeV8Streams.removeValue(forKey: pcId)
            await executor.deleteV8Stream(streamId: streamId, stopApp: stopApp, for: pcId)
        case let .patchV8StreamToSoundAlone(streamId):
            activeV8Streams[pcId]?.displayId = nil
            activeV8Streams[pcId]?.audioRoute = .deviceOnly
            await executor.patchV8StreamToSoundAlone(streamId: streamId, for: pcId)
        case let .postLegacyStopVideo(keepSoundAlone):
            await executor.postLegacyStopVideo(keepSoundAlone: keepSoundAlone, for: pcId)
        case .stopMoonlightStream: executor.stopMoonlightStream(for: pcId)
        case .revokeScreenGrant:
            activeV8Streams.removeValue(forKey: pcId)
            executor.revokeScreenGrant(for: pcId)
        case let .surfaceConflict(notice): executor.surfaceConflict(notice, for: pcId)
        case .surfaceAdminStopped: executor.surfaceAdminStopped(for: pcId)
        }
        return true
    }

    private func executeSync(_ effect: ScreenSessionEffect, for pcId: String, executor: any ScreenSyncEffectExecuting) -> Bool {
        switch effect {
        case let .openMediaLane(offer): return executor.openMediaLane(offer: offer, for: pcId)
        case .openPlaySurface: executor.openPlaySurface(for: pcId)
        case .closePlaySurface: executor.closePlaySurface(for: pcId)
        case .autoBindControllers: executor.autoBindControllers(for: pcId)
        case .teardownMediaLane:
            activeV8Streams.removeValue(forKey: pcId)
            executor.teardownMediaLane(for: pcId)
        case let .deleteV8Stream(streamId, stopApp):
            activeV8Streams.removeValue(forKey: pcId)
            executor.queueBackgroundDeleteV8Stream(streamId: streamId, stopApp: stopApp, for: pcId)
        case .patchV8StreamToSoundAlone:
            activeV8Streams[pcId]?.displayId = nil
            activeV8Streams[pcId]?.audioRoute = .deviceOnly
        case let .postLegacyStopVideo(keepSoundAlone):
            executor.queueBackgroundLegacyStopVideo(keepSoundAlone: keepSoundAlone, for: pcId)
        case .stopMoonlightStream: executor.stopMoonlightStream(for: pcId)
        case .revokeScreenGrant:
            activeV8Streams.removeValue(forKey: pcId)
            executor.revokeScreenGrant(for: pcId)
        case let .surfaceConflict(notice): executor.surfaceConflict(notice, for: pcId)
        case .surfaceAdminStopped: executor.surfaceAdminStopped(for: pcId)
        }
        return true
    }
}

package extension ScreenMultiStreamCoordinator {
    func displaySource(
        for mode: MultiStreamJoinMode,
        quick: StreamQuickSettings,
        displayMetrics: ScreenDisplayMetrics
    ) -> (source: CreateStreamRequestDto.DisplaySourceBody?, appIdOverride: String??, takeOver: Bool) {
        switch mode {
        case .takeOver:
            return (nil, nil, true)
        case let .watchTogether(displayId):
            let resolved = displayId.isEmpty ? nil : displayId
            return (.init(mode: "attach", displayId: resolved), .some(nil), false)
        case let .unusedPhysicalDisplay(displayId):
            return (.init(mode: "attach", displayId: displayId), nil, false)
        case .ownVirtualScreen:
            let dims = quick.resolution.dimensions ?? (width: displayMetrics.widthPx, height: displayMetrics.heightPx)
            let hz = quick.frameRate.fps ?? displayMetrics.maxFps
            let hdr10 = quick.hdr == .on || (quick.hdr == .auto && displayMetrics.supportsHdr10Display)
            let body = CreateStreamRequestDto.DisplaySourceBody(
                mode: "create_virtual",
                width: dims.width > 0 ? dims.width : nil,
                height: dims.height > 0 ? dims.height : nil,
                refreshHz: hz > 0 ? hz : nil,
                hdr10: hdr10
            )
            return (body, nil, false)
        }
    }

    func syncWithServerState(_ response: ScreenStateResponse, for pcId: String, executor: any ScreenSyncEffectExecuting) {
        syncAudioMetadataFromSelfEntry(response.roster.first(where: \.isSelf), for: pcId)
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
        dispatchSync(.serverStateRefreshed(snap), for: pcId, executor: executor)
    }

    func recordCreatedStream(ack: MultiStreamActionResponseDto, for pcId: String, executor: any ScreenEffectExecuting) async {
        let route = ack.streamEntry?.audioRoute ?? .withStream
        let source = ack.streamEntry?.audioSource ?? .systemDefault
        let offer = ack.toScreenStreamDto()
        let streamId = ack.streamId ?? offer.map { String($0.id) } ?? ""
        if !streamId.isEmpty {
            activeV8Streams[pcId] = ActiveV8StreamState(
                streamId: streamId,
                numericStreamId: offer?.id ?? UInt32(streamId) ?? 0,
                displayId: ack.displayId ?? ack.streamEntry?.displayId,
                details: ack.streamEntry,
                audioRoute: route,
                audioSource: source,
                audioChannels: offer?.audio?.channels ?? ack.audioChannels ?? ack.streamEntry?.audioChannels ?? 2,
                capturedChannels: offer?.audio?.capturedChannels
            )
        }
        guard let offer else { return }
        pendingCreatedOfferByPc[pcId] = offer
        let reducerRoute = ScreenAudioRouteV8(rawValue: route.rawValue) ?? .withStream
        let offerInfo = ScreenStreamOfferInfo(
            streamId: streamId,
            numericStreamId: offer.id,
            port: offer.port,
            salt: offer.salt,
            viewerTag: offer.viewerTag,
            aead: offer.aead,
            audioChannels: offer.audio?.channels ?? 0,
            capturedChannels: offer.audio?.capturedChannels
        )
        await dispatch(
            .http201StreamCreated(offer: offerInfo, displayId: ack.displayId ?? ack.streamEntry?.displayId, audioRoute: reducerRoute),
            for: pcId,
            executor: executor
        )
    }

    func recordHttpError(
        _ ack: MultiStreamActionResponseDto,
        operation: ScreenHttpOperation,
        for pcId: String,
        executor: any ScreenEffectExecuting
    ) async {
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
        let hadExplicitConflict = ack.httpStatus == 409 || ack.httpStatus == 503 || ack.fallbackAttachDisplayId != nil
        await dispatch(.httpError(payload), for: pcId, executor: executor)
        if !hadExplicitConflict, !(ack.httpStatus == 403 && ack.code == ProtocolConstants.authCodeScreenNotGranted) {
            let notice = MultiStreamConflictNotice(
                code: code,
                message: ack.error ?? "",
                fallbackAttachDisplayId: ack.fallbackAttachDisplayId,
                maxVirtualDisplays: ack.maxVirtualDisplays
            )
            executor.surfaceConflict(notice, for: pcId)
        }
    }

    func recordDisplaysRefreshed(
        _ response: ScreenDisplaysResponseDto,
        for pcId: String,
        executor: any ScreenEffectExecuting
    ) async {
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
        await dispatch(
            .displaysRefreshed(
                displays: displayInfos,
                driver: driverInfo,
                maxVirtualDisplays: response.maxVirtualDisplays,
                activeVirtualDisplays: response.activeVirtualDisplays
            ),
            for: pcId,
            executor: executor
        )
    }

    func patchAudioRoute(
        _ route: StreamAudioRouteV8,
        soundStrategy: String?,
        streamId: String,
        acceptLanguage: String?,
        on pcId: String,
        executor: any ScreenEffectExecuting
    ) async -> MultiStreamActionResponseDto {
        let previous = activeV8Streams[pcId]?.audioRoute
        activeV8Streams[pcId]?.audioRoute = route
        let ack = await restGateway.patchScreenStream(
            for: pcId,
            streamId: streamId,
            request: PatchStreamRequestDto(audioRoute: route, soundStrategy: soundStrategy),
            acceptLanguage: acceptLanguage
        )
        if ack.isSuccess {
            let confirmed = ack.streamEntry?.audioRoute ?? route
            activeV8Streams[pcId]?.audioRoute = confirmed
            let reducerRoute = ScreenAudioRouteV8(rawValue: confirmed.rawValue)
            await dispatch(
                .httpPatchSucceeded(streamId: ack.streamId, displayId: ack.displayId, audioRoute: reducerRoute),
                for: pcId,
                executor: executor
            )
        } else if let previous {
            activeV8Streams[pcId]?.audioRoute = previous
        }
        return ack
    }

    func patchAudioSource(
        _ source: ScreenAudioSourceV8,
        streamId: String,
        acceptLanguage: String?,
        on pcId: String
    ) async -> MultiStreamActionResponseDto {
        let previous = activeV8Streams[pcId]?.audioSource
        activeV8Streams[pcId]?.audioSource = source
        let ack = await restGateway.patchScreenStream(
            for: pcId,
            streamId: streamId,
            request: PatchStreamRequestDto(audioSource: source),
            acceptLanguage: acceptLanguage
        )
        if ack.isSuccess {
            activeV8Streams[pcId]?.audioSource = ack.streamEntry?.audioSource ?? source
        } else if let previous {
            activeV8Streams[pcId]?.audioSource = previous
        }
        return ack
    }

    func mergeDisplays(_ response: ScreenDisplaysResponseDto, into snap: inout PcScreenSnapshot) {
        var next = snap.state ?? ScreenStateResponse()
        next.displays = response.displays
        next.virtualDisplayDriver = response.virtualDisplayDriverInfo
        if var meta = next.multiStream {
            meta.maxVirtualDisplays = response.maxVirtualDisplays
            meta.activeVirtualDisplays = response.activeVirtualDisplays
            meta.canStartSeparateScreen = response.canStartSeparateScreen ?? meta.canStartSeparateScreen
            meta.canCreateVirtualDisplay = response.canCreateVirtualDisplay ?? meta.canCreateVirtualDisplay
            meta.hasUnusedPhysicalDisplay = response.hasUnusedPhysicalDisplay ?? meta.hasUnusedPhysicalDisplay
            meta.separateScreenReason = response.separateScreenReason ?? meta.separateScreenReason
            meta.virtualDisplayUnavailableReason = response.virtualDisplayUnavailableReason ?? meta.virtualDisplayUnavailableReason
            meta.displays = response.displays
            next.multiStream = meta
        }
        snap.state = next
    }

    func mergeStreamsRoster(_ response: ScreenStreamsRosterResponseDto, for pcId: String, into snap: inout PcScreenSnapshot) {
        let meta = response.multiStream
        syncAudioMetadataFromSelfEntry(meta.streams.first(where: \.isSelf), for: pcId)
        var next = snap.state ?? ScreenStateResponse()
        next.multiStream = meta
        if !meta.displays.isEmpty {
            next.displays = meta.displays
        }
        next.roster = meta.streams
        if let activeId = activeV8Streams[pcId]?.streamId {
            next.myStreamId = activeId
        }
        snap.state = next
    }

    func makeErrorScreenResponse(from ack: MultiStreamActionResponseDto) -> ScreenStateResponse {
        var err = ScreenStateResponse()
        err.httpStatus = ack.httpStatus
        err.reachable = ack.reachable
        err.error = ack.error
        err.code = ack.code
        return err
    }
}
