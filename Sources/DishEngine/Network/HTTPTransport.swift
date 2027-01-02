// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Low-level async HTTPS transport seam allowing deterministic sub-millisecond
/// unit testing of all Satellite REST clients without sockets or TLS handshakes.
package protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
    func data(for request: URLRequest, budget: TimeInterval) async throws -> (Data, URLResponse)
    func boundedData(for request: URLRequest, maxBytes: Int) async throws -> (Data, URLResponse, Bool)
}

package extension HTTPTransport {
    func data(for request: URLRequest, budget _: TimeInterval) async throws -> (Data, URLResponse) {
        try await data(for: request)
    }
}

/// Production `URLSession`-backed HTTPS transport enforcing TOFU certificate pinning.
/// Compiler-verified `Sendable` (`URLSession` is `Sendable` in Swift 6).
package final class URLSessionHTTPTransport: HTTPTransport, Sendable {
    private let session: URLSession
    private let pinVerifier: PinVerifier
    private let defaultBudget: TimeInterval

    package init(pinVerifier: @escaping PinVerifier, budget: TimeInterval = Outbound.hostBudget) {
        self.pinVerifier = pinVerifier
        defaultBudget = budget
        session = Outbound.satelliteSession(budget: budget, pins: pinVerifier)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    package func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    package func data(for request: URLRequest, budget: TimeInterval) async throws -> (Data, URLResponse) {
        if budget == defaultBudget {
            return try await session.data(for: request)
        }
        let scoped = Outbound.satelliteSession(budget: budget, pins: pinVerifier)
        defer { scoped.finishTasksAndInvalidate() }
        return try await scoped.data(for: request)
    }

    package func boundedData(for request: URLRequest, maxBytes: Int) async throws -> (Data, URLResponse, Bool) {
        let (bytes, response) = try await session.bytes(for: request)
        if let httpResponse = response as? HTTPURLResponse {
            if httpResponse.statusCode == 304 {
                return (Data(), response, false)
            }
            if httpResponse.expectedContentLength > Int64(maxBytes) {
                return (Data(), response, true)
            }
        }
        var body = Data()
        if let httpResponse = response as? HTTPURLResponse, httpResponse.expectedContentLength > 0 {
            body.reserveCapacity(min(Int(httpResponse.expectedContentLength), maxBytes))
        }
        for try await byte in bytes {
            if body.count == maxBytes {
                return (Data(), response, true)
            }
            body.append(byte)
        }
        return (body, response, false)
    }
}

/// One HTTP exchange's raw result before route-specific DTO decoding.
/// `status == 0` means the transport never produced an HTTP response.
package struct HTTPRawReply: Sendable {
    package var status = 0
    package var body = Data()
    package var etag: String?
    package var artVariant: String?
    package var artAspect: String?

    package var reachable: Bool {
        status != 0 || !body.isEmpty
    }

    package init(
        status: Int = 0,
        body: Data = Data(),
        etag: String? = nil,
        artVariant: String? = nil,
        artAspect: String? = nil
    ) {
        self.status = status
        self.body = body
        self.etag = etag
        self.artVariant = artVariant
        self.artAspect = artAspect
    }
}

/// Parameters for one Satellite REST route call.
package struct SatelliteRouteSpec: Sendable {
    package let path: String
    package let ip: String
    package let port: Int
    package let method: String
    package let body: Data?
    package let deviceId: String
    package let hmacProof: String
    package let acceptLanguage: String?
    package let ifNoneMatch: String?

    package init(
        path: String,
        ip: String,
        port: Int,
        method: String,
        body: Data? = nil,
        deviceId: String = "",
        hmacProof: String = "",
        acceptLanguage: String? = nil,
        ifNoneMatch: String? = nil
    ) {
        self.path = path
        self.ip = ip
        self.port = port
        self.method = method
        self.body = body
        self.deviceId = deviceId
        self.hmacProof = hmacProof
        self.acceptLanguage = acceptLanguage
        self.ifNoneMatch = ifNoneMatch
    }
}

/// Shared Satellite HTTPS request framing, HMAC auth headers, JSON decoding, and bounded GETs.
package final class SatelliteHTTPTransport: Sendable {
    package let transport: any HTTPTransport

    package init(transport: any HTTPTransport) {
        self.transport = transport
    }

    package convenience init(pinVerifier: @escaping PinVerifier) {
        self.init(transport: URLSessionHTTPTransport(pinVerifier: pinVerifier))
    }

    package func perform(_ spec: SatelliteRouteSpec) async -> HTTPRawReply {
        guard let req = makeRequest(spec, includeJsonContentType: true) else { return HTTPRawReply() }
        do {
            let (data, response) = try await transport.data(for: req)
            let httpResponse = response as? HTTPURLResponse
            let etag = httpResponse?.value(forHTTPHeaderField: "ETag")
            return HTTPRawReply(status: httpResponse?.statusCode ?? 0, body: data, etag: etag)
        } catch {
            return HTTPRawReply()
        }
    }

    package func performBoundedGet(_ spec: SatelliteRouteSpec, maxBytes: Int) async -> HTTPRawReply {
        guard let req = makeRequest(spec, includeJsonContentType: false) else { return HTTPRawReply() }
        do {
            let (data, response, exceeded) = try await transport.boundedData(for: req, maxBytes: maxBytes)
            guard let httpResponse = response as? HTTPURLResponse else { return HTTPRawReply() }
            let etag = httpResponse.value(forHTTPHeaderField: "ETag")
            let artVariant = nonEmpty(httpResponse.value(forHTTPHeaderField: "X-Dish-Art-Variant"))
            let artAspect = nonEmpty(httpResponse.value(forHTTPHeaderField: "X-Dish-Art-Aspect"))
            if exceeded {
                return HTTPRawReply(status: 413, body: Data(), etag: etag, artVariant: artVariant, artAspect: artAspect)
            }
            return HTTPRawReply(
                status: httpResponse.statusCode,
                body: data,
                etag: etag,
                artVariant: artVariant,
                artAspect: artAspect
            )
        } catch {
            return HTTPRawReply()
        }
    }

    package func performWithTimeout(
        path: String,
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        timeout: TimeInterval
    ) async -> SnapshotReply {
        guard let url = makeURL(ip: ip, port: port, path: path) else { return .unreachable }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        req.setValue(hmacProof, forHTTPHeaderField: "X-Hmac-Proof")
        do {
            let (data, response) = try await transport.data(for: req, budget: timeout)
            guard let status = (response as? HTTPURLResponse)?.statusCode else { return .unreachable }
            return .answered(status: status, body: data)
        } catch let failure as URLError where failure.code == .timedOut {
            return .timedOut
        } catch {
            return .unreachable
        }
    }

    package func decode<T: Decodable>(_ type: T.Type, from raw: HTTPRawReply) -> T? {
        guard raw.reachable, !raw.body.isEmpty else { return nil }
        return try? JSONDecoder().decode(type, from: raw.body)
    }

    private struct ErrorBody: Decodable {
        let code: String?
    }

    package func ack(_ raw: HTTPRawReply) -> RestReply {
        let code = decode(ErrorBody.self, from: raw)?.code ?? ""
        return RestReply(status: raw.status, bodyParsed: raw.reachable, code: code)
    }

    package func encodePathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private func makeURL(ip: String, port: Int, path: String) -> URL? {
        let authority = ip.contains(":") && !ip.hasPrefix("[") ? "[\(ip)]" : ip
        return URL(string: "https://\(authority):\(port)\(path)")
    }

    private func makeRequest(_ spec: SatelliteRouteSpec, includeJsonContentType: Bool) -> URLRequest? {
        guard let url = makeURL(ip: spec.ip, port: spec.port, path: spec.path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = spec.method
        if includeJsonContentType {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let acceptLanguage = spec.acceptLanguage, !acceptLanguage.isEmpty {
            req.setValue(acceptLanguage, forHTTPHeaderField: "Accept-Language")
        }
        if let ifNoneMatch = spec.ifNoneMatch, !ifNoneMatch.isEmpty {
            req.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }
        if !spec.deviceId.isEmpty {
            req.setValue(spec.deviceId, forHTTPHeaderField: "X-Device-Id")
        }
        if !spec.hmacProof.isEmpty {
            req.setValue(spec.hmacProof, forHTTPHeaderField: "X-Hmac-Proof")
        }
        req.httpBody = spec.body
        return req
    }
}
