// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Protocol 6 `/api/screen` REST routes on `HTTPClient`.
extension HTTPClient {

    /// `GET /api/screen` — current screen, apps, sound route, stream offer and ended reason.
    func getScreen(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String? = nil
    ) async -> ScreenStateResponse {
        let raw = await perform(
            path: "/api/screen",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampScreen(decode(ScreenStateResponse.self, from: raw), raw)
    }

    /// `POST /api/screen` — sparse delta write (only changed fields encoded).
    func postScreen(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        request: ScreenWriteRequest,
        acceptLanguage: String? = nil
    ) async -> ScreenStateResponse {
        let body = try? JSONEncoder().encode(request)
        let raw = await perform(
            path: "/api/screen",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampScreen(decode(ScreenStateResponse.self, from: raw), raw)
    }

    /// `DELETE /api/screen/apps/{id}` (or `?force=true` on D-96 escalation) —
    /// asks the PC to close an app, or force-close after the 8 s grace window.
    func deleteScreenApp(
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
        let raw = await perform(
            path: "/api/screen/apps/\(encodedId)\(query)",
            ip: ip,
            port: port,
            method: "DELETE",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampScreen(decode(ScreenStateResponse.self, from: raw), raw)
    }

    /// `GET /api/screen/targets` — Cast devices discovered by the PC (polled every 2 s while picker open).
    func getScreenTargets(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String
    ) async -> ScreenTargetsResponse {
        let raw = await perform(
            path: "/api/screen/targets",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return stampTargets(decode(ScreenTargetsResponse.self, from: raw), raw)
    }

    /// Protocol 7 `GET /api/host` — host MAC addresses (for zero-config WoL) and sleep capability.
    func getHostInfo(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String
    ) async -> HostInfoDto {
        let raw = await perform(
            path: "/api/host",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        var out = decode(HostInfoDto.self, from: raw) ?? HostInfoDto()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    /// Protocol 7 / D-104 `GET /api/screen/library` — full game & app library with
    /// artwork metadata and strong `ETag` / `304 Not Modified` support.
    func getScreenLibrary(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String? = nil,
        ifNoneMatch: String? = nil
    ) async -> ScreenLibraryResponse {
        let raw = await perform(
            path: "/api/screen/library",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage,
            ifNoneMatch: ifNoneMatch
        )
        var out = decode(ScreenLibraryResponse.self, from: raw) ?? ScreenLibraryResponse()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        out.etag = raw.etag ?? ifNoneMatch
        out.notModified = raw.status == 304
        return out
    }

    /// Protocol 7 / D-104 `GET /api/screen/apps/{id}/art?kind=<kind>` — fetches
    /// authenticated PNG/JPEG/WebP artwork bytes bounded to `<= 4 MiB` with
    /// magic-byte validation and `If-None-Match` / `304`.
    func getScreenAppArt(
        ip: String,
        port: Int,
        appId: String,
        kind: AppArtKind = .cover,
        deviceId: String,
        hmacProof: String,
        ifNoneMatch: String? = nil
    ) async -> AppArtworkFetchResult {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let encodedId = appId.addingPercentEncoding(withAllowedCharacters: allowed) ?? appId
        let raw = await performBoundedGet(
            path: "/api/screen/apps/\(encodedId)/art?kind=\(kind.rawValue)",
            ip: ip,
            port: port,
            deviceId: deviceId,
            hmacProof: hmacProof,
            ifNoneMatch: ifNoneMatch,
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

    /// Protocol 7 `POST /api/host/sleep` — puts the paired PC to sleep (`D-101`).
    func postHostSleep(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String
    ) async -> Bool {
        let raw = await perform(
            path: "/api/host/sleep",
            ip: ip,
            port: port,
            method: "POST",
            body: Data("{}".utf8),
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return (200 ... 299).contains(raw.status)
    }

    private func performBoundedGet(
        path: String,
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        ifNoneMatch: String?,
        maxBytes: Int
    ) async -> RawReply {
        guard let req = makeBoundedGetRequest(
            path: path,
            ip: ip,
            port: port,
            deviceId: deviceId,
            hmacProof: hmacProof,
            ifNoneMatch: ifNoneMatch
        ) else { return RawReply() }
        do {
            let (bytes, response) = try await session.bytes(for: req)
            guard let httpResponse = response as? HTTPURLResponse else { return RawReply() }
            return try await readBoundedBody(bytes: bytes, response: httpResponse, maxBytes: maxBytes)
        } catch {
            return RawReply()
        }
    }

    private func makeBoundedGetRequest(
        path: String,
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        ifNoneMatch: String?
    ) -> URLRequest? {
        let authority = ip.contains(":") && !ip.hasPrefix("[") ? "[\(ip)]" : ip
        guard let url = URL(string: "https://\(authority):\(port)\(path)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        if let ifNoneMatch, !ifNoneMatch.isEmpty {
            req.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }
        if !deviceId.isEmpty {
            req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        }
        if !hmacProof.isEmpty {
            req.setValue(hmacProof, forHTTPHeaderField: "X-Hmac-Proof")
        }
        return req
    }

    private func readBoundedBody(
        bytes: URLSession.AsyncBytes,
        response: HTTPURLResponse,
        maxBytes: Int
    ) async throws -> RawReply {
        let status = response.statusCode
        let etag = response.value(forHTTPHeaderField: "ETag")
        let artVariant = nonEmpty(response.value(forHTTPHeaderField: "X-Dish-Art-Variant"))
        let artAspect = nonEmpty(response.value(forHTTPHeaderField: "X-Dish-Art-Aspect"))
        if status == 304 {
            return RawReply(status: status, body: Data(), etag: etag, artVariant: artVariant, artAspect: artAspect)
        }
        if response.expectedContentLength > Int64(maxBytes) {
            return RawReply(status: 413, body: Data(), etag: etag, artVariant: artVariant, artAspect: artAspect)
        }
        var body = Data()
        if response.expectedContentLength > 0 {
            body.reserveCapacity(min(Int(response.expectedContentLength), maxBytes))
        }
        for try await byte in bytes {
            if body.count == maxBytes {
                return RawReply(status: 413, body: Data(), etag: etag, artVariant: artVariant, artAspect: artAspect)
            }
            body.append(byte)
        }
        return RawReply(status: status, body: body, etag: etag, artVariant: artVariant, artAspect: artAspect)
    }

    func stampScreen(_ decoded: ScreenStateResponse?, _ raw: RawReply) -> ScreenStateResponse {
        var out = decoded ?? ScreenStateResponse()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    private func stampTargets(_ decoded: ScreenTargetsResponse?, _ raw: RawReply) -> ScreenTargetsResponse {
        var out = decoded ?? ScreenTargetsResponse()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }
}
