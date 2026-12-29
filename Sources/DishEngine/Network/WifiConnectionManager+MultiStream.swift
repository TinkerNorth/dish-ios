// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Protocol 8 multi-stream and Chromecast receiver overlay methods on `WifiConnectionManager`.
extension WifiConnectionManager {

    /// Updates the additive `clientFormFactor` sent on `PUT /api/connections`.
    package func setClientFormFactor(_ formFactor: String) {
        http.setClientFormFactor(formFactor)
    }

    /// True when the connection settled Protocol 8 or newer.
    func speaksProtocol8(for id: String) -> Bool {
        guard let conn = connections[id] else { return false }
        return ProtocolConstants.settledSpeaksV8(conn.settledProtocolVersion)
    }

    /// `GET /api/screen/displays` — returns physical and virtual displays on a v8 host.
    func fetchScreenDisplays(for id: String) async -> ScreenDisplaysResponseDto {
        guard let conn = connections[id], conn.hasLiveSession else {
            return ScreenDisplaysResponseDto()
        }
        let response = await http.getScreenDisplays(
            ip: conn.server.ip,
            port: conn.server.httpPort,
            deviceId: deviceId,
            hmacProof: proofFor(id)
        )
        if response.verdict == .unauthorized || isTerminalAuthCode(response.code) {
            handleTerminalAuth(id, loud: false)
        }
        return response
    }

    /// `POST /api/screen/streams` — opens a v8 multi-stream session.
    func createScreenStream(
        for id: String,
        request: CreateStreamRequestDto,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        guard let conn = connections[id], conn.hasLiveSession else {
            return MultiStreamActionResponseDto()
        }
        let response = await http.postScreenStream(
            ip: conn.server.ip,
            port: conn.server.httpPort,
            deviceId: deviceId,
            hmacProof: proofFor(id),
            request: request,
            acceptLanguage: acceptLanguage
        )
        handleMultiStreamAuth(response, for: id, conn: conn)
        return response
    }

    /// `PATCH /api/screen/streams/{streamId}` — sparse delta update on a v8 stream.
    func patchScreenStream(
        for id: String,
        streamId: String,
        request: PatchStreamRequestDto,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        guard let conn = connections[id], conn.hasLiveSession else {
            return MultiStreamActionResponseDto()
        }
        let response = await http.patchScreenStream(
            ip: conn.server.ip,
            port: conn.server.httpPort,
            streamId: streamId,
            deviceId: deviceId,
            hmacProof: proofFor(id),
            request: request,
            acceptLanguage: acceptLanguage
        )
        handleMultiStreamAuth(response, for: id, conn: conn)
        return response
    }

    /// `DELETE /api/screen/streams/{streamId}` — stops this or a peer's v8 stream.
    func deleteScreenStream(
        for id: String,
        streamId: String,
        stopApp: Bool = false,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        guard let conn = connections[id], conn.hasLiveSession else {
            return MultiStreamActionResponseDto()
        }
        let response = await http.deleteScreenStream(
            ip: conn.server.ip,
            port: conn.server.httpPort,
            streamId: streamId,
            stopApp: stopApp,
            deviceId: deviceId,
            hmacProof: proofFor(id),
            acceptLanguage: acceptLanguage
        )
        handleMultiStreamAuth(response, for: id, conn: conn)
        return response
    }

    /// `POST /api/screen/streams/{streamId}/input-policy` — updates a viewer's input policy.
    func updateStreamInputPolicy(
        for id: String,
        streamId: String,
        policy: StreamInputPolicyDto
    ) async -> MultiStreamActionResponseDto {
        guard let conn = connections[id], conn.hasLiveSession else {
            return MultiStreamActionResponseDto()
        }
        let response = await http.postStreamInputPolicy(
            ip: conn.server.ip,
            port: conn.server.httpPort,
            streamId: streamId,
            policy: policy,
            deviceId: deviceId,
            hmacProof: proofFor(id)
        )
        handleMultiStreamAuth(response, for: id, conn: conn)
        return response
    }

    /// `POST /api/screen/roster/panic-mute` — toggles guest panic mute.
    func setRosterPanicMute(for id: String, muted: Bool) async -> MultiStreamActionResponseDto {
        guard let conn = connections[id], conn.hasLiveSession else {
            return MultiStreamActionResponseDto()
        }
        let response = await http.postRosterPanicMute(
            ip: conn.server.ip,
            port: conn.server.httpPort,
            muted: muted,
            deviceId: deviceId,
            hmacProof: proofFor(id)
        )
        handleMultiStreamAuth(response, for: id, conn: conn)
        return response
    }

    /// `POST /api/screen/overlay` — sets Chromecast receiver telemetry overlay mode.
    func setCastOverlayMode(_ mode: CastOverlayMode, on id: String) async -> Bool {
        guard let conn = connections[id], conn.hasLiveSession else { return false }
        return await http.postCastOverlay(
            ip: conn.server.ip,
            port: conn.server.httpPort,
            mode: mode,
            deviceId: deviceId,
            hmacProof: proofFor(id)
        )
    }

    private func handleMultiStreamAuth(
        _ response: MultiStreamActionResponseDto,
        for id: String,
        conn: WifiConnection
    ) {
        if response.unauthorized || response.verdict == .unauthorized {
            handleTerminalAuth(id, loud: false)
            return
        }
        if response.screenNotGranted {
            conn.screenGranted = false
            screenGrants.recordGrant(false, for: id)
            onScreenGrantChanged?(id, false, conn.screenDenyReason)
        }
    }
}
