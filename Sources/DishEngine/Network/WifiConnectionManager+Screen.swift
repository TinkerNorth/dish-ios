// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Protocol 6 `/api/screen` control-plane methods on `WifiConnectionManager`.
extension WifiConnectionManager {

    /// `GET /api/screen` for a live session. Updates `conn.lastScreenEpoch` and
    /// persists remembered apps on 200. Handles terminal 401 and 403 revocation.
    func fetchScreen(for id: String, acceptLanguage: String? = nil) async -> ScreenStateResponse {
        guard let conn = connections[id], conn.hasLiveSession else {
            return ScreenStateResponse()
        }
        let server = conn.server
        let response = await http.getScreen(
            ip: server.ip,
            port: server.httpPort,
            deviceId: deviceId,
            hmacProof: proofFor(id),
            acceptLanguage: acceptLanguage
        )
        handleScreenResponse(response, for: id, conn: conn)
        return response
    }

    /// `POST /api/screen` sparse delta write (only changed fields encoded).
    func writeScreen(
        for id: String,
        request: ScreenWriteRequest,
        acceptLanguage: String? = nil
    ) async -> ScreenStateResponse {
        guard let conn = connections[id], conn.hasLiveSession else {
            return ScreenStateResponse()
        }
        let server = conn.server
        let response = await http.postScreen(
            ip: server.ip,
            port: server.httpPort,
            deviceId: deviceId,
            hmacProof: proofFor(id),
            request: request,
            acceptLanguage: acceptLanguage
        )
        handleScreenResponse(response, for: id, conn: conn)
        return response
    }

    /// Captures the live session's endpoint and auth proof BEFORE any
    /// synchronous `markDisconnected()` and sends `POST /api/screen` in a
    /// tracked task so `closeSessionsForBackground` / `disconnect` awaits it
    /// before sending `DELETE /api/connections/{id}`.
    @discardableResult
    func sendScreenStopBeforeClose(
        for id: String,
        request: ScreenWriteRequest,
        acceptLanguage: String? = nil
    ) -> Task<Void, Never>? {
        guard let conn = connections[id], conn.hasLiveSession else { return nil }
        let server = conn.server
        let did = deviceId
        let proof = proofFor(id)
        let http = http
        let previous = pendingBackgroundStops[id]
        let task = Task.detached(priority: .userInitiated) {
            await previous?.value
            _ = await http.postScreen(
                ip: server.ip,
                port: server.httpPort,
                deviceId: did,
                hmacProof: proof,
                request: request,
                acceptLanguage: acceptLanguage
            )
        }
        pendingBackgroundStops[id] = task
        return task
    }

    /// `DELETE /api/screen/apps/{id}` (or `?force=true` on D-96 escalation) —
    /// asks the PC to close an app gracefully, or force-close after 8 s.
    func closeScreenApp(
        _ appId: String,
        on id: String,
        force: Bool = false,
        acceptLanguage: String? = nil
    ) async -> ScreenStateResponse {
        guard let conn = connections[id], conn.hasLiveSession else {
            return ScreenStateResponse()
        }
        let server = conn.server
        let response = await http.deleteScreenApp(
            ip: server.ip,
            port: server.httpPort,
            appId: appId,
            force: force,
            deviceId: deviceId,
            hmacProof: proofFor(id),
            acceptLanguage: acceptLanguage
        )
        handleScreenResponse(response, for: id, conn: conn)
        return response
    }

    /// `GET /api/screen/targets` — one Cast-device discovery read (polled every 2 s while picker is open).
    func fetchScreenTargets(for id: String) async -> ScreenTargetsResponse {
        guard let conn = connections[id], conn.hasLiveSession else {
            return ScreenTargetsResponse()
        }
        let server = conn.server
        let response = await http.getScreenTargets(
            ip: server.ip,
            port: server.httpPort,
            deviceId: deviceId,
            hmacProof: proofFor(id)
        )
        if response.verdict == .unauthorized || isTerminalAuthCode(response.code) {
            handleTerminalAuth(id, loud: false)
        }
        return response
    }

    /// Polls `GET /api/screen/targets` immediately and every `intervalNs` (2 s by
    /// default) until the returned task is cancelled.
    func startScreenTargetsPolling(
        for id: String,
        intervalNs: UInt64 = 2_000_000_000,
        onUpdate: @escaping @MainActor (ScreenTargetsResponse) -> Void
    ) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let response = await fetchScreenTargets(for: id)
                guard !Task.isCancelled else { return }
                onUpdate(response)
                try? await Task.sleep(nanoseconds: intervalNs)
            }
        }
    }

    /// `GET /api/screen/library` — D-104 full offline game library with strong `ETag`
    /// and `304 Not Modified` conditional caching.
    func fetchScreenLibrary(
        for id: String,
        ifNoneMatch: String? = nil,
        acceptLanguage: String? = nil
    ) async -> ScreenLibraryResponse {
        guard let conn = connections[id], conn.hasLiveSession else {
            return ScreenLibraryResponse()
        }
        let server = conn.server
        let response = await http.getScreenLibrary(
            ip: server.ip,
            port: server.httpPort,
            deviceId: deviceId,
            hmacProof: proofFor(id),
            acceptLanguage: acceptLanguage,
            ifNoneMatch: ifNoneMatch
        )
        if response.verdict == .unauthorized || isTerminalAuthCode(response.code) {
            handleTerminalAuth(id, loud: false)
        }
        return response
    }

    /// `GET /api/screen/apps/{appId}/art?kind=<kind>` — authenticated TOFU+HMAC+ETag
    /// offline artwork bytes for `AppArtworkCache`.
    func fetchScreenAppArt(
        for id: String,
        appId: String,
        kind: AppArtKind = .cover,
        ifNoneMatch: String? = nil
    ) async -> AppArtworkFetchResult {
        guard let server = connections[id]?.server ?? knownServer(id) else {
            return AppArtworkFetchResult()
        }
        let proof = proofFor(id)
        guard !proof.isEmpty else { return AppArtworkFetchResult() }
        return await http.getScreenAppArt(
            ip: server.ip,
            port: server.httpPort,
            appId: appId,
            kind: kind,
            deviceId: deviceId,
            hmacProof: proof,
            ifNoneMatch: ifNoneMatch
        )
    }

    private func handleScreenResponse(_ response: ScreenStateResponse, for id: String, conn: WifiConnection) {
        if response.unauthorized || response.verdict == .unauthorized {
            handleTerminalAuth(id, loud: false)
            return
        }
        if response.screenNotGranted {
            conn.screenGranted = false
            screenGrants.recordGrant(false, for: id)
            onScreenGrantChanged?(id, false, conn.screenDenyReason)
            return
        }
        guard response.httpStatus == 200 else { return }
        conn.lastScreenEpoch = response.epoch
        if !response.apps.isEmpty {
            screenGrants.recordApps(response.apps, for: id)
        }
    }
}
