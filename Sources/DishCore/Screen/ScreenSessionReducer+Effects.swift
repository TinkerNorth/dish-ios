// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure transition function and effects for `ScreenPcState` (`arch/03` Phase 0,
// `MS-IOS-01..08`, `ERR-WIRE-05`, `ERR-WIRE-08`, `ERR-WIRE-13`).

import Foundation

/// Structured HTTP error payload delivered to `reduceScreenSession(_:_:)`.
package struct ScreenHttpErrorPayload: Equatable, Sendable {
    package let operation: ScreenHttpOperation
    package let status: Int
    package let code: String?
    package let error: String
    package let fallbackAttachDisplayId: String?
    package let maxVirtualDisplays: Int?
    package let installedVersion: String?
    package let bundledVersion: String?

    package init(
        operation: ScreenHttpOperation,
        status: Int,
        code: String? = nil,
        error: String = "",
        fallbackAttachDisplayId: String? = nil,
        maxVirtualDisplays: Int? = nil,
        installedVersion: String? = nil,
        bundledVersion: String? = nil
    ) {
        self.operation = operation
        self.status = status
        self.code = code
        self.error = error
        self.fallbackAttachDisplayId = fallbackAttachDisplayId
        self.maxVirtualDisplays = maxVirtualDisplays
        self.installedVersion = installedVersion
        self.bundledVersion = bundledVersion
    }
}

/// Inputs to `reduceScreenSession(_:_:)`.
package enum ScreenSessionEvent: Equatable, Sendable {
    case http201StreamCreated(offer: ScreenStreamOfferInfo, displayId: String?, audioRoute: ScreenAudioRouteV8)
    case httpPatchSucceeded(streamId: String?, displayId: String?, audioRoute: ScreenAudioRouteV8?)
    case httpDeleteSucceeded(streamId: String)
    case httpError(ScreenHttpErrorPayload)
    case serverStateRefreshed(ScreenPcSnapshot)
    case displaysRefreshed(
        displays: [ScreenDisplayInfo],
        driver: VirtualDisplayDriverInfo,
        maxVirtualDisplays: Int,
        activeVirtualDisplays: Int
    )
    case leaveRequested(keepSoundAlone: Bool)
    case backgrounded
    case mediaStreamEnded(numericStreamId: UInt32, reason: ScreenEndReason)
    case connectionDropped
    case grantChanged(granted: Bool)
}

/// Side effects emitted by `reduceScreenSession(_:_:)`.
package enum ScreenSessionEffect: Equatable, Sendable {
    case openMediaLane(ScreenStreamOfferInfo)
    case openPlaySurface
    case closePlaySurface
    case autoBindControllers
    case teardownMediaLane
    case deleteV8Stream(streamId: String, stopApp: Bool)
    case patchV8StreamToSoundAlone(streamId: String)
    case postLegacyStopVideo(keepSoundAlone: Bool)
    case stopMoonlightStream
    case revokeScreenGrant
    case surfaceConflict(MultiStreamConflictNotice)
    case surfaceAdminStopped
}

/// Pure Screen session transition function enforcing v8 lifecycle invariants by construction.
package func reduceScreenSession(
    _ state: ScreenPcState,
    _ event: ScreenSessionEvent
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    switch event {
    case let .http201StreamCreated(offer, displayId, audioRoute):
        var next = state
        next.ownership = .v8(
            streamId: offer.streamId,
            numericStreamId: offer.numericStreamId,
            displayId: displayId,
            audioRoute: audioRoute
        )
        next.joinConflict = nil
        return (next, [.openMediaLane(offer), .openPlaySurface, .autoBindControllers])
    case let .httpPatchSucceeded(streamId, displayId, audioRoute):
        return reducePatchSucceeded(state, streamId: streamId, displayId: displayId, audioRoute: audioRoute)
    case let .httpDeleteSucceeded(streamId):
        return reduceDeleteSucceeded(state, streamId: streamId)
    case let .httpError(payload):
        return reduceHttpError(state, payload)
    case let .serverStateRefreshed(snapshot):
        return reduceServerStateRefreshed(state, snapshot: snapshot)
    case let .displaysRefreshed(displays, driver, maxVirtual, activeVirtual):
        return reduceDisplaysRefreshed(
            state,
            displays: displays,
            driver: driver,
            maxVirtual: maxVirtual,
            activeVirtual: activeVirtual
        )
    case let .leaveRequested(keepSoundAlone):
        return reduceStopOwnership(state, keepSoundAlone: keepSoundAlone)
    case .backgrounded:
        return reduceStopOwnership(state, keepSoundAlone: false)
    case let .mediaStreamEnded(numericStreamId, reason):
        return reduceMediaStreamEnded(state, numericStreamId: numericStreamId, reason: reason)
    case .connectionDropped:
        return reduceConnectionDropped(state)
    case let .grantChanged(granted):
        return reduceGrantChanged(state, granted: granted)
    }
}

private func reducePatchSucceeded(
    _ state: ScreenPcState,
    streamId: String?,
    displayId: String?,
    audioRoute: ScreenAudioRouteV8?
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    if case let .v8(existingId, numericId, existingDisplay, existingRoute) = next.ownership {
        let resolvedId = streamId ?? existingId
        next.ownership = .v8(
            streamId: resolvedId,
            numericStreamId: UInt32(resolvedId) ?? numericId,
            displayId: displayId ?? existingDisplay,
            audioRoute: audioRoute ?? existingRoute
        )
    }
    return (next, [])
}

private func reduceDeleteSucceeded(
    _ state: ScreenPcState,
    streamId: String
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    if case let .v8(activeId, _, _, _) = next.ownership, activeId == streamId {
        next.ownership = .none
        return (next, [.teardownMediaLane, .closePlaySurface])
    }
    return (next, [])
}

private func reduceDisplaysRefreshed(
    _ state: ScreenPcState,
    displays: [ScreenDisplayInfo],
    driver: VirtualDisplayDriverInfo,
    maxVirtual: Int,
    activeVirtual: Int
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    next.displays = displays
    next.virtualDisplayDriver = driver
    next.maxVirtualDisplays = maxVirtual
    next.activeVirtualDisplays = activeVirtual
    return (next, [])
}

private func reduceConnectionDropped(_ state: ScreenPcState) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    let hadLane = next.ownership != .none
    next.ownership = .none
    next.joinConflict = nil
    return (next, hadLane ? [.teardownMediaLane, .closePlaySurface] : [])
}

private func reduceGrantChanged(
    _ state: ScreenPcState,
    granted: Bool
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    next.screenGranted = granted
    if !granted, next.ownership != .none {
        next.ownership = .none
        return (next, [.teardownMediaLane, .closePlaySurface])
    }
    return (next, [])
}

private func reduceHttpError(
    _ state: ScreenPcState,
    _ payload: ScreenHttpErrorPayload
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    // MS-IOS-04 / ERR-WIRE-08: ONLY explicit SCREEN_NOT_GRANTED revokes the persisted grant.
    if payload.status == 403, payload.code == ProtocolConstants.authCodeScreenNotGranted {
        next.screenGranted = false
        next.ownership = .none
        return (next, [.revokeScreenGrant, .teardownMediaLane, .closePlaySurface])
    }
    if payload.status == 409 || payload.status == 503 || payload.fallbackAttachDisplayId != nil {
        let notice = MultiStreamConflictNotice(
            code: payload.code ?? "CONFLICT",
            message: payload.error,
            fallbackAttachDisplayId: payload.fallbackAttachDisplayId,
            maxVirtualDisplays: payload.maxVirtualDisplays,
            installedVersion: payload.installedVersion,
            bundledVersion: payload.bundledVersion
        )
        next.joinConflict = notice
        return (next, [.surfaceConflict(notice)])
    }
    return (next, [])
}

private func reduceServerStateRefreshed(
    _ state: ScreenPcState,
    snapshot: ScreenPcSnapshot
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    next.snapshot = snapshot
    if !snapshot.displays.isEmpty {
        next.displays = snapshot.displays
    }
    if snapshot.maxVirtualDisplays > 0 || snapshot.activeVirtualDisplays > 0 {
        next.maxVirtualDisplays = snapshot.maxVirtualDisplays
        next.activeVirtualDisplays = snapshot.activeVirtualDisplays
    }
    // MS-IOS-01: Active v8 stream is IMMUNE to legacy `video == .none/.other` or `stream == nil`
    // in Guest-scoped `GET /api/screen` snapshots — teardown occurs only on explicit end/delete/drop.
    return (next, [])
}

private func reduceStopOwnership(
    _ state: ScreenPcState,
    keepSoundAlone: Bool
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    switch state.ownership {
    case .none:
        return (next, [])
    case let .v8(streamId, numericId, _, _):
        if keepSoundAlone {
            next.ownership = .v8(streamId: streamId, numericStreamId: numericId, displayId: nil, audioRoute: .deviceOnly)
            return (next, [.patchV8StreamToSoundAlone(streamId: streamId), .closePlaySurface])
        }
        next.ownership = .none
        return (next, [.deleteV8Stream(streamId: streamId, stopApp: false), .teardownMediaLane, .closePlaySurface])
    case .legacy:
        next.ownership = .none
        return (next, [.postLegacyStopVideo(keepSoundAlone: keepSoundAlone), .teardownMediaLane, .closePlaySurface])
    case .moonlight:
        next.ownership = .none
        return (next, [.stopMoonlightStream, .closePlaySurface])
    }
}

private func reduceMediaStreamEnded(
    _ state: ScreenPcState,
    numericStreamId: UInt32,
    reason: ScreenEndReason
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    let matches: Bool = switch state.ownership {
    case let .v8(_, activeId, _, _): activeId == numericStreamId
    case let .legacy(activeId, _, _, _): activeId == numericStreamId
    case .none, .moonlight: false
    }
    guard matches else { return (next, []) }
    next.ownership = .none
    var effects: [ScreenSessionEffect] = [.teardownMediaLane, .closePlaySurface]
    if reason == .adminStopped {
        effects.append(.surfaceAdminStopped)
    }
    return (next, effects)
}
