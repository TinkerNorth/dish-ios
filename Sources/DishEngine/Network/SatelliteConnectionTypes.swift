// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation

/// Opaque handle to cancel an active continuous discovery browser.
package struct SatelliteContinuousDiscoveryHandle {
    package let cancel: @Sendable () -> Void

    package init(cancel: @escaping @Sendable () -> Void) {
        self.cancel = cancel
    }
}

/// The LAN as one call: Bonjour browse for `_satellite._udp`, plus optional
/// continuous foreground browsing.
package struct SatelliteDiscoveryPaths {
    let scan: @Sendable () async -> SatelliteScanResult
    let startContinuous: (@Sendable (@escaping @MainActor @Sendable ([DiscoveredServer], Bool) -> Void)
        -> SatelliteContinuousDiscoveryHandle)?

    package init(
        scan: @escaping @Sendable () async -> SatelliteScanResult,
        startContinuous: (@Sendable (@escaping @MainActor @Sendable ([DiscoveredServer], Bool) -> Void)
            -> SatelliteContinuousDiscoveryHandle)? = nil
    ) {
        self.scan = scan
        self.startContinuous = startContinuous
    }

    package static let live = SatelliteDiscoveryPaths(
        scan: {
            let mdns = await MdnsBrowser.discover()
            return SatelliteScanResult(mdns: mdns.found, localNetworkDenied: mdns.localNetworkDenied)
        },
        startContinuous: { onUpdate in
            let browse = MdnsBrowser.startContinuous { update in
                Task { @MainActor in
                    onUpdate(update.found, update.localNetworkDenied)
                }
            }
            return SatelliteContinuousDiscoveryHandle(cancel: browse.cancel)
        }
    )
}

enum SatelliteScanTrigger {
    case user
    case pageOpened
}

package struct SatelliteScanResult {
    let mdns: [DiscoveredServer]
    let localNetworkDenied: Bool

    package init(mdns: [DiscoveredServer], localNetworkDenied: Bool = false) {
        self.mdns = mdns
        self.localNetworkDenied = localNetworkDenied
    }

    var merged: [DiscoveredServer] {
        mergeDiscovered(mdns)
    }

    var failure: ConnectionFailure? {
        if localNetworkDenied {
            return .localNetworkDenied
        }
        return merged.isEmpty ? .noServersFound : nil
    }
}

package struct SatelliteApprovalPolling: Sendable {
    let intervalMs: Int
    package let timeoutMs: Int
    let uptimeSeconds: @Sendable () -> TimeInterval

    package init(
        intervalMs: Int,
        timeoutMs: Int,
        uptimeSeconds: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.intervalMs = intervalMs
        self.timeoutMs = timeoutMs
        self.uptimeSeconds = uptimeSeconds
    }

    package static let standard = SatelliteApprovalPolling(intervalMs: 2000, timeoutMs: 120_000)
}

struct SatelliteRetryState {
    var attempt = 0
    var nextRetryAtMs: Int64 = 0
    var suppressed = false
}

struct SatelliteSessionGrant: Equatable {
    let connectionId: String
    let tokenHex: String
    let saltHex: String
}

enum SatelliteOpenOutcome: Equatable {
    case unauthorized
    case versionMismatch(supported: Int, supportedMin: Int)
    case refused
    case granted(SatelliteSessionGrant)
}

enum SatelliteOfferStep: Equatable {
    case retryLower
    case failed(ConnectionFailure)
}

enum SatelliteSessionCodec {
    nonisolated static func classifyOpen(_ resp: SessionResponse) -> SatelliteOpenOutcome {
        if resp.unauthorized || resp.verdict == .unauthorized {
            return .unauthorized
        }
        if resp.verdict == .versionMismatch {
            return .versionMismatch(supported: resp.supportedProtocol, supportedMin: resp.supportedProtocolMin)
        }
        guard resp.reachable, let cid = resp.connectionId, let token = resp.token, let salt = resp.sessionSalt else {
            return .refused
        }
        return .granted(SatelliteSessionGrant(connectionId: cid, tokenHex: token, saltHex: salt))
    }

    nonisolated static func sessionMaterial(
        tokenHex: String,
        saltHex: String,
        pairingKey: Data
    ) -> (token: UInt32, key: SymmetricKey)? {
        guard let tokenData = hexDecode(tokenHex), tokenData.count == 4,
              let saltData = hexDecode(saltHex),
              saltData.count == ProtocolConstants.sessionSaltSize || saltData.count == ProtocolConstants.sessionSaltSizeV7 else
        {
            return nil
        }
        let token = tokenData.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return (token, SessionCrypto.deriveSessionKey(pairingKey: pairingKey, salt: saltData, token: token))
    }

    nonisolated static func versionFailure(for verdict: ProtocolVerdict) -> ConnectionFailure {
        switch verdict {
        case .updateDish: .dishUpdateRequired
        case .updateSatellite: .satelliteUpdateRequired
        case .unusable, .retryLower, .settled: .protocolMismatch
        }
    }
}

func refusedOpenFailure(identityChanged: Bool, httpStatus: Int = 0, reachable: Bool, detail: String?) -> ConnectionFailure {
    if identityChanged {
        return .identityChanged
    }
    if httpStatus == 503 {
        return .serverBusy
    }
    guard reachable else { return .unreachable(detail: detail ?? "") }
    return .sessionRefused(detail: detail)
}
