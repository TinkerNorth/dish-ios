// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Synchronization
import XCTest
@testable import DishEngine

/// Sub-millisecond unit tests covering `SatelliteControlHTTPClient`,
/// `SatelliteScreenHTTPClient`, and `SatelliteMultiStreamHTTPClient` over a
/// pure in-memory `StubHTTPTransport` (zero sockets, zero TLS handshakes).
final class HTTPClientTests: XCTestCase {

    private final class StubHTTPTransport: HTTPTransport, Sendable {
        private struct State {
            var requests: [URLRequest] = []
            var budgets: [TimeInterval] = []
            var nextStatus = 200
            var nextHeaders: [String: String] = [:]
            var nextBody = Data()
            var nextError: (any Error)?
        }

        private let state = Mutex(State())

        func enqueue(
            status: Int = 200,
            headers: [String: String] = [:],
            body: Data = Data(),
            error: (any Error)? = nil
        ) {
            state.withLock { box in
                box.nextStatus = status
                box.nextHeaders = headers
                box.nextBody = body
                box.nextError = error
            }
        }

        var recordedRequests: [URLRequest] {
            state.withLock { $0.requests }
        }

        var recordedBudgets: [TimeInterval] {
            state.withLock { $0.budgets }
        }

        func data(for request: URLRequest, budget: TimeInterval) async throws -> (Data, URLResponse) {
            state.withLock { $0.budgets.append(budget) }
            return try await data(for: request)
        }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            let (status, headers, body, error) = state.withLock { box -> (Int, [String: String], Data, (any Error)?) in
                box.requests.append(request)
                return (box.nextStatus, box.nextHeaders, box.nextBody, box.nextError)
            }
            if let error {
                throw error
            }
            guard let url = request.url ?? URL(string: "https://127.0.0.1:9443"),
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: status,
                      httpVersion: "HTTP/1.1",
                      headerFields: headers
                  ) else { throw URLError(.badServerResponse) }
            return (body, response)
        }

        func boundedData(for request: URLRequest, maxBytes: Int) async throws -> (Data, URLResponse, Bool) {
            let (body, response) = try await data(for: request)
            if body.count > maxBytes {
                return (Data(), response, true)
            }
            return (body, response, false)
        }
    }

    func testControlClientPutSessionAttachesAuthHeadersAndFormFactor() async throws {
        let stub = StubHTTPTransport()
        stub.enqueue(status: 200, body: Data(#"{"connectionId":"c-1","token":"tok"}"#.utf8))
        let client = SatelliteControlHTTPClient(transport: SatelliteHTTPTransport(transport: stub))
        client.setClientFormFactor("tablet")
        XCTAssertEqual(client.currentClientFormFactor, "tablet")

        let reply = await client.putSession(
            ip: "fe80::1",
            port: 9443,
            deviceId: "dev-1",
            deviceName: "iPad",
            hmacProof: "proof-hex",
            controllers: [],
            mouseControl: true,
            requestScreen: true
        )
        XCTAssertEqual(reply.httpStatus, 200)
        XCTAssertEqual(reply.connectionId, "c-1")

        let req = try XCTUnwrap(stub.recordedRequests.last)
        XCTAssertEqual(req.httpMethod, "PUT")
        XCTAssertEqual(req.url?.absoluteString, "https://[fe80::1]:9443/api/connections")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Device-Id"), "dev-1")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Hmac-Proof"), "proof-hex")
    }

    func testControlClientDiagnosticsDistinguishesTimeoutAndUnreachable() async {
        let stub = StubHTTPTransport()
        let client = SatelliteControlHTTPClient(transport: SatelliteHTTPTransport(transport: stub))

        stub.enqueue(error: URLError(.timedOut))
        let timedOut = await client.getConnectionDiagnostics(
            ip: "10.0.0.5",
            port: 9443,
            connectionId: "c-1",
            deviceId: "d",
            hmacProof: "p",
            timeout: 2
        )
        XCTAssertEqual(timedOut, .timedOut)
        XCTAssertEqual(stub.recordedBudgets, [2], "the snapshot budget rides as a whole-request budget, not an idle timer")

        stub.enqueue(error: URLError(.cannotConnectToHost))
        let unreachable = await client.getConnectionDiagnostics(
            ip: "10.0.0.5",
            port: 9443,
            connectionId: "c-1",
            deviceId: "d",
            hmacProof: "p",
            timeout: 2
        )
        XCTAssertEqual(unreachable, .unreachable)

        stub.enqueue(status: 204)
        let slept = await client.postHostSleep(ip: "10.0.0.5", port: 9443, deviceId: "d", hmacProof: "p")
        XCTAssertTrue(slept)
    }

    func testScreenClientHandlesLibraryEtag304AndBoundedArtworkValidation() async {
        let stub = StubHTTPTransport()
        let client = SatelliteScreenHTTPClient(transport: SatelliteHTTPTransport(transport: stub))

        stub.enqueue(status: 304, headers: ["ETag": "\"v2\""])
        let notModified = await client.getScreenLibrary(
            ip: "10.0.0.5",
            port: 9443,
            deviceId: "d",
            hmacProof: "p",
            acceptLanguage: "bs-BA",
            ifNoneMatch: "\"v2\""
        )
        XCTAssertTrue(notModified.notModified)
        XCTAssertEqual(notModified.etag, "\"v2\"")
        XCTAssertEqual(stub.recordedRequests.last?.value(forHTTPHeaderField: "Accept-Language"), "bs-BA")

        let pngBytes = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE,
            0x00, 0x00, 0x00, 0x01, 0x49, 0x44, 0x41, 0x54, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
        ])
        stub.enqueue(
            status: 200,
            headers: ["ETag": "\"art-1\"", "X-Dish-Art-Variant": "cover", "X-Dish-Art-Aspect": "2:3"],
            body: pngBytes
        )
        let art = await client.getScreenAppArt(ip: "10.0.0.5", port: 9443, appId: "steam/42", deviceId: "d", hmacProof: "p")
        XCTAssertEqual(art.data, pngBytes)
        XCTAssertEqual(art.etag, "\"art-1\"")
        XCTAssertEqual(art.variant, "cover")
        XCTAssertEqual(art.aspect, "2:3")

        // Oversized payload (> 4 MiB) is rejected as HTTP 413 with nil artwork data.
        let oversized = Data(repeating: 0x89, count: AppArtworkValidation.maxImageBytes + 1)
        stub.enqueue(status: 200, body: oversized)
        let rejected = await client.getScreenAppArt(ip: "10.0.0.5", port: 9443, appId: "big", deviceId: "d", hmacProof: "p")
        XCTAssertNil(rejected.data)
    }

    func testMultiStreamClientHandles403Revocation409ConflictAndOverlayPost() async throws {
        let stub = StubHTTPTransport()
        let client = SatelliteMultiStreamHTTPClient(transport: SatelliteHTTPTransport(transport: stub))

        stub.enqueue(status: 403, body: Data(#"{"code":"SCREEN_NOT_GRANTED","error":"denied"}"#.utf8))
        let revoked = await client.postScreenStream(
            ip: "10.0.0.5",
            port: 9443,
            deviceId: "d",
            hmacProof: "p",
            request: CreateStreamRequestDto(takeOver: true)
        )
        XCTAssertEqual(revoked.httpStatus, 403)
        XCTAssertTrue(revoked.screenNotGranted)

        stub.enqueue(status: 409, body: Data(#"{"code":"VIRTUAL_DISPLAY_LIMIT","fallbackAttachDisplayId":"disp-0"}"#.utf8))
        let conflict = await client.postScreenStream(
            ip: "10.0.0.5",
            port: 9443,
            deviceId: "d",
            hmacProof: "p",
            request: CreateStreamRequestDto(takeOver: false)
        )
        XCTAssertEqual(conflict.httpStatus, 409)
        XCTAssertEqual(conflict.fallbackAttachDisplayId, "disp-0")

        stub.enqueue(status: 200)
        let ok = await client.postCastOverlay(ip: "10.0.0.5", port: 9443, mode: .pinned, deviceId: "d", hmacProof: "p")
        XCTAssertTrue(ok)
        let req = try XCTUnwrap(stub.recordedRequests.last)
        XCTAssertEqual(req.url?.path, "/api/screen/overlay")
    }
}
