// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Protocol 8 multi-stream and Chromecast overlay REST routes on `HTTPClient`.
extension HTTPClient {

    /// `GET /api/screen/streams` — lists active multi-stream roster (`ERR-WIRE-09`).
    func getScreenStreams(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String
    ) async -> ScreenStreamsRosterResponseDto {
        let raw = await perform(
            path: "/api/screen/streams",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        var out = decode(ScreenStreamsRosterResponseDto.self, from: raw) ?? ScreenStreamsRosterResponseDto()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    /// `GET /api/screen/displays` — lists host physical & virtual displays.
    func getScreenDisplays(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String
    ) async -> ScreenDisplaysResponseDto {
        let raw = await perform(
            path: "/api/screen/displays",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        var out = decode(ScreenDisplaysResponseDto.self, from: raw) ?? ScreenDisplaysResponseDto()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    /// `POST /api/screen/streams` — creates a Protocol 8 multi-stream (watch together or virtual screen).
    func postScreenStream(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        request: CreateStreamRequestDto,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        let body = try? JSONEncoder().encode(request)
        let raw = await perform(
            path: "/api/screen/streams",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampMultiStreamAction(decode(MultiStreamActionResponseDto.self, from: raw), raw)
    }

    /// `PATCH /api/screen/streams/{id}` — sparse live update on an existing v8 stream.
    func patchScreenStream(
        ip: String,
        port: Int,
        streamId: String,
        deviceId: String,
        hmacProof: String,
        request: PatchStreamRequestDto,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        let encodedId = encodePathSegment(streamId)
        let body = try? JSONEncoder().encode(request)
        let raw = await perform(
            path: "/api/screen/streams/\(encodedId)",
            ip: ip,
            port: port,
            method: "PATCH",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampMultiStreamAction(decode(MultiStreamActionResponseDto.self, from: raw), raw)
    }

    /// `DELETE /api/screen/streams/{id}?stopApp=...` — leaves or disconnects a v8 stream.
    func deleteScreenStream(
        ip: String,
        port: Int,
        streamId: String,
        stopApp: Bool = false,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        let encodedId = encodePathSegment(streamId)
        let query = stopApp ? "?stopApp=true" : "?stopApp=false"
        let raw = await perform(
            path: "/api/screen/streams/\(encodedId)\(query)",
            ip: ip,
            port: port,
            method: "DELETE",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampMultiStreamAction(decode(MultiStreamActionResponseDto.self, from: raw), raw)
    }

    /// `POST /api/screen/streams/{id}/input-policy` — updates a viewer's input policy (`admin` only).
    func postStreamInputPolicy(
        ip: String,
        port: Int,
        streamId: String,
        policy: StreamInputPolicyDto,
        deviceId: String,
        hmacProof: String
    ) async -> MultiStreamActionResponseDto {
        let encodedId = encodePathSegment(streamId)
        let body = try? JSONEncoder().encode(InputPolicyUpdateRequestDto(policy: policy))
        let raw = await perform(
            path: "/api/screen/streams/\(encodedId)/input-policy",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return stampMultiStreamAction(decode(MultiStreamActionResponseDto.self, from: raw), raw)
    }

    /// `POST /api/screen/roster/panic-mute` — toggles admin panic mute for all guest streams.
    func postRosterPanicMute(
        ip: String,
        port: Int,
        muted: Bool,
        deviceId: String,
        hmacProof: String
    ) async -> MultiStreamActionResponseDto {
        let body = try? JSONEncoder().encode(RosterPanicMuteRequestDto(muted: muted))
        let raw = await perform(
            path: "/api/screen/roster/panic-mute",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return stampMultiStreamAction(decode(MultiStreamActionResponseDto.self, from: raw), raw)
    }

    /// `POST /api/screen/overlay` — sets the Chromecast receiver telemetry HUD mode (`off | intro | pinned`).
    func postCastOverlay(
        ip: String,
        port: Int,
        mode: CastOverlayMode,
        deviceId: String,
        hmacProof: String
    ) async -> Bool {
        let body = try? JSONEncoder().encode(CastOverlayRequestDto(mode: mode))
        let raw = await perform(
            path: "/api/screen/overlay",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return (200 ... 299).contains(raw.status)
    }

    private func stampMultiStreamAction(
        _ decoded: MultiStreamActionResponseDto?,
        _ raw: RawReply
    ) -> MultiStreamActionResponseDto {
        var out = decoded ?? MultiStreamActionResponseDto()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    private func encodePathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }
}
