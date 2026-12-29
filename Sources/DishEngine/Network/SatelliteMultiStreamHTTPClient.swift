// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Focused Satellite Protocol 8 multi-stream, displays, input-policy, panic-mute,
/// and Chromecast overlay REST client.
package final class SatelliteMultiStreamHTTPClient: Sendable {
    private let transport: SatelliteHTTPTransport

    package init(transport: SatelliteHTTPTransport) {
        self.transport = transport
    }

    package func getScreenStreams(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String
    ) async -> ScreenStreamsRosterResponseDto {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen/streams",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        var out = transport.decode(ScreenStreamsRosterResponseDto.self, from: raw) ?? ScreenStreamsRosterResponseDto()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    package func getScreenDisplays(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String
    ) async -> ScreenDisplaysResponseDto {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen/displays",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        var out = transport.decode(ScreenDisplaysResponseDto.self, from: raw) ?? ScreenDisplaysResponseDto()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    package func postScreenStream(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        request: CreateStreamRequestDto,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        let body = try? JSONEncoder().encode(request)
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen/streams",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        ))
        return stampAction(transport.decode(MultiStreamActionResponseDto.self, from: raw), raw)
    }

    package func patchScreenStream(
        ip: String,
        port: Int,
        streamId: String,
        deviceId: String,
        hmacProof: String,
        request: PatchStreamRequestDto,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        let encodedId = transport.encodePathSegment(streamId)
        let body = try? JSONEncoder().encode(request)
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen/streams/\(encodedId)",
            ip: ip,
            port: port,
            method: "PATCH",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        ))
        return stampAction(transport.decode(MultiStreamActionResponseDto.self, from: raw), raw)
    }

    package func deleteScreenStream(
        ip: String,
        port: Int,
        streamId: String,
        stopApp: Bool = false,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        let encodedId = transport.encodePathSegment(streamId)
        let query = stopApp ? "?stopApp=true" : "?stopApp=false"
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen/streams/\(encodedId)\(query)",
            ip: ip,
            port: port,
            method: "DELETE",
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        ))
        return stampAction(transport.decode(MultiStreamActionResponseDto.self, from: raw), raw)
    }

    package func postStreamInputPolicy(
        ip: String,
        port: Int,
        streamId: String,
        policy: StreamInputPolicyDto,
        deviceId: String,
        hmacProof: String
    ) async -> MultiStreamActionResponseDto {
        let encodedId = transport.encodePathSegment(streamId)
        let body = try? JSONEncoder().encode(InputPolicyUpdateRequestDto(policy: policy))
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen/streams/\(encodedId)/input-policy",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        return stampAction(transport.decode(MultiStreamActionResponseDto.self, from: raw), raw)
    }

    package func postRosterPanicMute(
        ip: String,
        port: Int,
        muted: Bool,
        deviceId: String,
        hmacProof: String
    ) async -> MultiStreamActionResponseDto {
        let body = try? JSONEncoder().encode(RosterPanicMuteRequestDto(muted: muted))
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen/roster/panic-mute",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        return stampAction(transport.decode(MultiStreamActionResponseDto.self, from: raw), raw)
    }

    package func postCastOverlay(
        ip: String,
        port: Int,
        mode: CastOverlayMode,
        deviceId: String,
        hmacProof: String
    ) async -> Bool {
        let body = try? JSONEncoder().encode(CastOverlayRequestDto(mode: mode))
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen/overlay",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        return (200 ... 299).contains(raw.status)
    }

    private func stampAction(
        _ decoded: MultiStreamActionResponseDto?,
        _ raw: HTTPRawReply
    ) -> MultiStreamActionResponseDto {
        var out = decoded ?? MultiStreamActionResponseDto()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }
}
