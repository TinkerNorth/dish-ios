// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Async pair handshake with a Satellite server: HTTPS `POST /api/pair` on
/// the client API port plus the path-B `GET /api/pair/status` poll (contract
/// §Pairing). Mirrors dish-linux `Network/PairingClient` + dish-android's
/// `PairingApproval`.
///
/// Both PIN paths ride the same POST:
/// - **Path A** (operator PIN): the satellite's PIN typed into this dish →
///   the response carries the shared key directly.
/// - **Path B** (client PIN): this dish shows `clientPin`, the operator
///   approves it on the satellite → the response is `pending:true` and the
///   key arrives via the status poll exactly once.
///
/// `protocolVersion` rides in every request; an incompatible server rejects
/// with 409, surfaced as `Outcome.versionMismatch` (terminal — gap G5).
///
/// TLS trust is TOFU cert-pinning, not CA validation: the session's
/// `TofuPinningDelegate` hands the peer cert to the composition root's
/// `PinVerifier`, which pins on first contact and aborts on mismatch — the
/// classifier then reports `.unreachable`, exactly like a dropped connection.
final class PairingClient: Sendable {

    private struct Request: Encodable {
        let deviceId: String
        let deviceName: String
        let pin: String
        let clientPin: String
        let protocolVersion: Int
    }

    /// Classification of a `PairResponse` — the manager fans this out to an
    /// error banner, the PIN dialog, the approval poll, or the openSession
    /// path. Mirrors dish-linux `PairingClient::Outcome` plus the protocol-1
    /// arms.
    enum Outcome: Equatable {
        case success(sharedKeyHex: String)
        /// Path B accepted: poll `/api/pair/status` for the operator's decision.
        case pendingApproval
        case authRequired
        /// HTTP 403 `pairingWindowClosed`: Path B pairing window is closed on Satellite.
        case pairingWindowClosed
        /// HTTP 429 `rateLimited`: too many pairing requests; wait `retryAfterSec`.
        case rateLimited(retryAfterSec: Int?)
        /// 429 `pinBurned` lockout: wait for `retryAfterSec` before retrying.
        case pinBurned(retryAfterSec: Int?)
        /// 409 with the satellite's range; `settleRejected` decides whether
        /// a lower offer can still open a session (contract §Versioning).
        case versionMismatch(supported: Int, supportedMin: Int)
        case unreachable(String)
    }

    /// Pure classifier. Driven only by fields on the response so it's
    /// trivially unit-testable.
    static func classify(_ response: PairResponse) -> Outcome {
        // Same 64-hex gate as the path-B poll: a malformed key must never
        // classify as success and get persisted.
        if response.ok, let key = response.sharedKey, isSharedKeyHex(key) {
            return .success(sharedKeyHex: key)
        }
        if response.httpStatus == 409 {
            return .versionMismatch(supported: response.supportedProtocol, supportedMin: response.supportedProtocolMin)
        }
        if response.httpStatus == 403 || response.error == ProtocolConstants.pairErrorPairingWindowClosed {
            return .pairingWindowClosed
        }
        if response.pinBurned || response.error == ProtocolConstants.pairErrorPinBurned {
            return .pinBurned(retryAfterSec: response.retryAfterSec)
        }
        if response.httpStatus == 429 || response.error == ProtocolConstants.pairErrorRateLimited {
            return .rateLimited(retryAfterSec: response.retryAfterSec)
        }
        if response.pending {
            return .pendingApproval
        }
        if response.reachable {
            return .authRequired
        }
        return .unreachable(response.error ?? "Server unreachable")
    }

    /// One `/api/pair/status` answer as the approval reducer reads it.
    static func approvalReply(_ response: PairStatusResponse) -> ApprovalReply {
        ApprovalReply(reachable: response.reachable, status: response.status, sharedKey: response.sharedKey)
    }

    /// Path-B client PIN: four digits, matching the satellite's own PIN
    /// format so the two screens read identically when the operator compares
    /// them. Passing `excluding` guarantees `Try again` always mints a
    /// strictly different PIN. The generator is injectable so tests can pin
    /// the shape.
    static func generateClientPin(
        excluding previous: String? = nil,
        using generator: inout some RandomNumberGenerator
    ) -> String {
        for _ in 0 ..< 16 {
            let pin = (0 ..< pairingPinDigits).map { _ in String(Int.random(in: 0 ... 9, using: &generator)) }.joined()
            if pin != previous {
                return pin
            }
        }
        let leading = previous?.first == "0" ? "1" : "0"
        return leading + String(repeating: "0", count: max(0, pairingPinDigits - 1))
    }

    static func generateClientPin(excluding previous: String? = nil) -> String {
        var generator = SystemRandomNumberGenerator()
        return generateClientPin(excluding: previous, using: &generator)
    }

    // MARK: - Transport

    private let session: URLSession

    /// `pinVerifier` composes the TOFU verdict ladder against the pin
    /// registry (see `WifiConnectionManager.makePinVerifier`).
    init(pinVerifier: @escaping PinVerifier) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 5
        cfg.waitsForConnectivity = false
        session = URLSession(
            configuration: cfg,
            delegate: TofuPinningDelegate(verifier: pinVerifier),
            delegateQueue: nil
        )
    }

    deinit {
        // URLSession retains its delegate until invalidated.
        session.finishTasksAndInvalidate()
    }

    /// `POST /api/pair`. Exactly one of `pin` / `clientPin` should be
    /// non-empty (both empty = the probe legacy callers used; the protocol-1
    /// server answers 200 `{"ok":false,...}`, classified `.authRequired`).
    /// `reachable` is true iff a JSON body arrived — every network-level
    /// failure path returns `reachable = false` so the caller can surface
    /// "Server unreachable — has it moved networks?" instead of trapping the
    /// user behind a PIN prompt they can't satisfy.
    func pair(
        ip: String,
        port: Int,
        deviceId: String,
        deviceName: String,
        pin: String,
        clientPin: String = "",
        protocolVersion: Int = ProtocolConstants.protocolVersion
    ) async -> PairResponse {
        guard let url = URL(string: "https://\(ip):\(port)/api/pair") else {
            return PairResponse(ok: false, error: "bad url")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONEncoder().encode(Request(
            deviceId: deviceId,
            deviceName: deviceName,
            pin: pin,
            clientPin: clientPin,
            protocolVersion: protocolVersion
        )) else {
            return PairResponse(ok: false, error: "encode failed")
        }
        req.httpBody = body

        do {
            let (data, response) = try await session.data(for: req)
            let httpResponse = response as? HTTPURLResponse
            let status = httpResponse?.statusCode ?? 0
            let headerRetry = httpResponse?.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            guard !data.isEmpty, var parsed = try? JSONDecoder().decode(PairResponse.self, from: data) else {
                let isKnownErrorStatus = status == 403 || status == 429
                let fallbackError = status == 403
                    ? ProtocolConstants.pairErrorPairingWindowClosed
                    : (status == 429 ? ProtocolConstants.pairErrorRateLimited : "malformed response")
                return PairResponse(
                    ok: false,
                    pinBurned: false,
                    retryAfterSec: headerRetry,
                    error: fallbackError,
                    httpStatus: status,
                    reachable: isKnownErrorStatus
                )
            }
            if parsed.retryAfterSec == nil {
                parsed.retryAfterSec = headerRetry
            }
            parsed.httpStatus = status
            parsed.reachable = true
            return parsed
        } catch {
            // Network-level failure: connect refused, timeout, DNS, TLS
            // (including a TOFU mismatch abort). `reachable` stays false.
            return PairResponse(ok: false, error: error.localizedDescription)
        }
    }

    /// `GET /api/pair/status?deviceId=…` — the path-B poll. Unauthenticated
    /// (it exists to bootstrap trust); the staged key is handed back exactly
    /// once on approval.
    func pairStatus(ip: String, port: Int, deviceId: String) async -> PairStatusResponse {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = ip
        comps.port = port
        comps.path = "/api/pair/status"
        comps.queryItems = [URLQueryItem(name: "deviceId", value: deviceId)]
        guard let url = comps.url else { return PairStatusResponse() }
        do {
            let (data, response) = try await session.data(from: url)
            let httpResponse = response as? HTTPURLResponse
            let status = httpResponse?.statusCode ?? 0
            let headerRetry = httpResponse?.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            guard !data.isEmpty,
                  var parsed = try? JSONDecoder().decode(PairStatusResponse.self, from: data) else
            {
                var failed = PairStatusResponse()
                failed.httpStatus = status
                failed.retryAfterSec = headerRetry
                failed.reachable = status == 403 || status == 429
                return failed
            }
            if parsed.retryAfterSec == nil {
                parsed.retryAfterSec = headerRetry
            }
            parsed.httpStatus = status
            parsed.reachable = true
            return parsed
        } catch {
            return PairStatusResponse()
        }
    }
}
