// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Focused Satellite Protocol 6/7 screen, Cast targets, offline library, and
/// bounded artwork REST client.
package final class SatelliteScreenHTTPClient: Sendable {
    private let transport: SatelliteHTTPTransport

    package init(transport: SatelliteHTTPTransport) {
        self.transport = transport
    }

    package func getScreen(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String? = nil
    ) async -> ScreenStateResponse {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        ))
        return stampScreen(transport.decode(ScreenStateResponse.self, from: raw), raw)
    }

    package func postScreen(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        request: ScreenWriteRequest,
        acceptLanguage: String? = nil
    ) async -> ScreenStateResponse {
        let body = try? JSONEncoder().encode(request)
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        ))
        return stampScreen(transport.decode(ScreenStateResponse.self, from: raw), raw)
    }

    package func deleteScreenApp(
        ip: String,
        port: Int,
        appId: String,
        force: Bool = false,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String? = nil
    ) async -> ScreenStateResponse {
        let encodedId = appId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appId
        let query = force ? "?force=true" : ""
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen/apps/\(encodedId)\(query)",
            ip: ip,
            port: port,
            method: "DELETE",
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        ))
        return stampScreen(transport.decode(ScreenStateResponse.self, from: raw), raw)
    }

    package func getScreenTargets(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String
    ) async -> ScreenTargetsResponse {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen/targets",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        var out = transport.decode(ScreenTargetsResponse.self, from: raw) ?? ScreenTargetsResponse()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    package func getScreenLibrary(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String? = nil,
        ifNoneMatch: String? = nil
    ) async -> ScreenLibraryResponse {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/screen/library",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage,
            ifNoneMatch: ifNoneMatch
        ))
        var out = transport.decode(ScreenLibraryResponse.self, from: raw) ?? ScreenLibraryResponse()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        out.etag = raw.etag ?? ifNoneMatch
        out.notModified = raw.status == 304
        return out
    }

    package func getScreenAppArt(
        ip: String,
        port: Int,
        appId: String,
        kind: AppArtKind = .cover,
        deviceId: String,
        hmacProof: String,
        ifNoneMatch: String? = nil
    ) async -> AppArtworkFetchResult {
        let encodedId = transport.encodePathSegment(appId)
        let raw = await transport.performBoundedGet(
            SatelliteRouteSpec(
                path: "/api/screen/apps/\(encodedId)/art?kind=\(kind.rawValue)",
                ip: ip,
                port: port,
                method: "GET",
                deviceId: deviceId,
                hmacProof: hmacProof,
                ifNoneMatch: ifNoneMatch
            ),
            maxBytes: AppArtworkValidation.maxImageBytes
        )
        if raw.status == 304 {
            return AppArtworkFetchResult(
                data: nil,
                etag: raw.etag ?? ifNoneMatch,
                notModified: true,
                variant: raw.artVariant,
                aspect: raw.artAspect
            )
        }
        guard raw.status == 200, AppArtworkValidation.isValidImagePayload(raw.body) else {
            return AppArtworkFetchResult()
        }
        return AppArtworkFetchResult(
            data: raw.body,
            etag: raw.etag,
            notModified: false,
            variant: raw.artVariant,
            aspect: raw.artAspect
        )
    }

    private func stampScreen(_ decoded: ScreenStateResponse?, _ raw: HTTPRawReply) -> ScreenStateResponse {
        var out = decoded ?? ScreenStateResponse()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }
}
