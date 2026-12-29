// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation
import Synchronization

/// Whose attempt failed: one the person made, which its rows word, or a
/// silent one of the pool's, which they word only when it says something
/// the person must act on.
package enum AttemptKind: Equatable {
    case own
    case silent
}

package enum ConnectionEvent: Equatable {
    case pairingRequired(DiscoveredServer)
    case failure(serverId: String, ConnectionFailure, attempt: AttemptKind)
    case scanFailed(ConnectionFailure)
    case pairingFailed(serverId: String, failure: ConnectionFailure)
}

enum ConnectIntent {
    case userInitiated
    case autoReconnect
    case retryAfterDeath
}

func attemptKind(_ intent: ConnectIntent) -> AttemptKind {
    switch intent {
    case .userInitiated: .own
    case .autoReconnect, .retryAfterDeath: .silent
    }
}

/// Hosts whose presented TLS certificate mismatched the stored TOFU pin, or
/// hosts recently forgotten whose stale in-flight requests must never re-pin.
final class PinMismatchLog: Sendable {
    private let hosts = Mutex<Set<String>>([])

    func record(_ host: String) {
        hosts.withLock { hosts in hosts.formUnion([host]) }
    }

    func consume(_ host: String) -> Bool {
        hosts.withLock { $0.remove(host) != nil }
    }

    func contains(_ host: String) -> Bool {
        hosts.withLock { $0.contains(host) }
    }

    func clear(_ host: String) {
        hosts.withLock { _ = $0.remove(host) }
    }
}

/// Owns Satellite TOFU pin verification, HMAC proof derivation, device identity,
/// HTTP/Pairing transport instances, and forget self-unpair teardown.
@MainActor
final class SatelliteAuthContext {
    let store: ConnectionStore
    let deviceName: @MainActor () -> String
    lazy var deviceId = store.getOrCreateDeviceId()
    let pinMismatches = PinMismatchLog()
    let forgottenHosts = PinMismatchLog()
    lazy var pairing = PairingClient(pinVerifier: makePinVerifier())
    lazy var httpTransport = SatelliteHTTPTransport(pinVerifier: makePinVerifier())
    lazy var http = SatelliteControlHTTPClient(transport: httpTransport)

    init(store: ConnectionStore, deviceName: @escaping @MainActor () -> String) {
        self.store = store
        self.deviceName = deviceName
    }

    func makePinVerifier() -> PinVerifier {
        let pins = store.pins
        let mismatches = pinMismatches
        let forgotten = forgottenHosts
        return { host, der in
            let presented = sha256FingerprintHex(der)
            switch tofuVerdict(pinned: pins.pin(host: host), presented: presented) {
            case .trustFirstUse:
                if forgotten.contains(host) {
                    return false
                }
                pins.setPin(host: host, fingerprintHex: presented)
                return true
            case .match:
                return true
            case .mismatch:
                mismatches.record(host)
                return false
            }
        }
    }

    func pairingKeyData(for id: String) -> Data? {
        guard let hex = store.sharedKey(for: id), hex.count == 64,
              let data = hexToBytes(hex), data.count == 32 else { return nil }
        return data
    }

    func proofFor(_ id: String) -> String {
        guard let key = pairingKeyData(for: id) else { return "" }
        return SessionCrypto.hmacProofHex(pairingKey: key, deviceId: deviceId)
    }

    func unreachableFailure(_ server: DiscoveredServer, detail: String) -> ConnectionFailure {
        if pinMismatches.consume(server.ip) {
            return .identityChanged
        }
        return .unreachable(detail: detail)
    }

    struct ForgetTeardown {
        let endpoint: (ip: String, httpPort: Int)?
        let expectedPin: String?
        let proof: String
        let deviceId: String
        let connectionId: String?
        let pendingScreenStop: Task<Void, Never>?
    }

    func captureForgetTeardown(
        id: String,
        endpoint: (ip: String, httpPort: Int)?,
        otherUsesIp: Bool,
        connectionId: String?,
        pendingScreenStop: Task<Void, Never>?
    ) -> ForgetTeardown {
        if let ip = endpoint?.ip, !otherUsesIp {
            forgottenHosts.record(ip)
        }
        return ForgetTeardown(
            endpoint: endpoint,
            expectedPin: endpoint.flatMap { store.certPin(host: $0.ip) },
            proof: proofFor(id),
            deviceId: deviceId,
            connectionId: connectionId,
            pendingScreenStop: pendingScreenStop
        )
    }

    func sendForgetTeardown(_ teardown: ForgetTeardown) {
        guard let endpoint = teardown.endpoint, !teardown.proof.isEmpty || teardown.connectionId != nil else { return }
        let expectedPin = teardown.expectedPin
        let verifier: PinVerifier = { _, der in
            guard let expectedPin else { return true }
            return sha256FingerprintHex(der) == expectedPin
        }
        let proof = teardown.proof
        let did = teardown.deviceId
        let connectionId = teardown.connectionId
        let pendingScreenStop = teardown.pendingScreenStop
        Task.detached(priority: .userInitiated) {
            await pendingScreenStop?.value
            let client = SatelliteControlHTTPClient(pinVerifier: verifier)
            if !proof.isEmpty {
                await client.unpair(ip: endpoint.ip, port: endpoint.httpPort, deviceId: did, hmacProof: proof)
            }
            if let connectionId {
                await client.deleteSession(
                    ip: endpoint.ip,
                    port: endpoint.httpPort,
                    connectionId: connectionId,
                    deviceId: did,
                    hmacProof: proof
                )
            }
        }
    }
}
