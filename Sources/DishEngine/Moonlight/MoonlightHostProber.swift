// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Owns Moonlight plaintext & mutual-TLS `/serverinfo`, `/applist`, `/appasset`,
/// `/cancel` probes, live `verifiedHostIds`, `probeAnsweredHostIds`, `hostFacts`,
/// and `hostApps`.
@MainActor
@Observable
final class MoonlightHostProber {
    var verifiedHostIds: Set<String> = []
    var probeAnsweredHostIds: Set<String> = []
    var hostFacts: [String: MoonlightServerInfo] = [:]
    var hostApps: [String: [MoonlightApp]] = [:]

    @ObservationIgnored let gateway: any MoonlightHostGateway
    @ObservationIgnored private let store: MoonlightHostStore
    @ObservationIgnored private let uniqueIdProvider: @MainActor () -> String
    @ObservationIgnored private let nonce: () -> String

    init(
        gateway: any MoonlightHostGateway,
        store: MoonlightHostStore,
        uniqueId: @escaping @MainActor () -> String,
        nonce: @escaping () -> String
    ) {
        self.gateway = gateway
        self.store = store
        uniqueIdProvider = uniqueId
        self.nonce = nonce
    }

    func markVerified(_ hostId: String) {
        verifiedHostIds.insert(hostId)
    }

    func clearVerified(_ hostId: String) {
        verifiedHostIds.remove(hostId)
    }

    func noteFacts(_ hostId: String, _ info: MoonlightServerInfo) {
        hostFacts[hostId] = info
    }

    func migrateHost(from oldId: String, to newId: String) {
        verifiedHostIds.remove(oldId)
        verifiedHostIds.remove(newId)
        if probeAnsweredHostIds.remove(oldId) != nil {
            probeAnsweredHostIds.insert(newId)
        }
        if let apps = hostApps.removeValue(forKey: oldId) {
            hostApps[newId] = apps
        }
        if let facts = hostFacts.removeValue(forKey: oldId) {
            hostFacts[newId] = facts
        }
    }

    func forgetHost(_ id: String) {
        hostFacts.removeValue(forKey: id)
        hostApps.removeValue(forKey: id)
        verifiedHostIds.remove(id)
        probeAnsweredHostIds.remove(id)
    }

    func clearProbeAnswered(hostId: String? = nil) {
        if let hostId {
            probeAnsweredHostIds.remove(hostId)
        } else {
            probeAnsweredHostIds.removeAll()
        }
    }

    /// Silent `/serverinfo` reachability probe used during D-116 Wake-on-LAN
    /// polling so non-mDNS / manual-IP Moonlight hosts settle online cleanly.
    func probeWakeReachability(_ host: MoonlightHost) async -> Bool {
        guard let info = await plainServerInfo(host.endpoint) else {
            probeAnsweredHostIds.remove(host.id)
            return false
        }
        noteFacts(host.id, info)
        probeAnsweredHostIds.insert(host.id)
        return true
    }

    func probe(
        _ host: MoonlightHost,
        epoch: Int,
        isForgotten: (String, Int) -> Bool,
        keepFirstUniqueId: (String, MoonlightServerInfo) -> Void,
        onTrustRevoked: (String) -> Void = { _ in }
    ) async -> MoonlightProbe {
        let plain = await plainServerInfo(host.endpoint)
        if isForgotten(host.id, epoch) {
            return .forgotten
        }
        if let plain {
            noteFacts(host.id, plain)
            keepFirstUniqueId(host.id, plain)
        } else {
            probeAnsweredHostIds.remove(host.id)
        }
        let record = store.host(id: host.id).flatMap { ($0.paired || $0.refused) ? $0 : nil }
        guard let plain else { return MoonlightProbe(trust: record == nil ? .unreachable : .remembered) }
        let storedId = record?.uniqueId ?? ""
        if !storedId.isEmpty, !plain.uniqueId.isEmpty, plain.uniqueId != storedId {
            onTrustRevoked(host.id)
            return MoonlightProbe(trust: .replaced)
        }
        return await probeOverMutualTls(
            host,
            holdsAPairing: record != nil,
            epoch: epoch,
            isForgotten: isForgotten,
            onTrustRevoked: onTrustRevoked
        )
    }

    func plainServerInfo(_ endpoint: MoonlightEndpoint) async -> MoonlightServerInfo? {
        let reply = await gateway.getPlain(
            MoonlightUrls.serverInfo(endpoint, tls: false, uniqueId: uniqueIdProvider(), nonce: nonce()),
            timeout: MoonlightHttpTransport.plainTimeout
        )
        guard reply.ok else { return nil }
        return MoonlightXml.serverInfo(reply.body)
    }

    func probeEndpoint(host: String, port: UInt16) async -> AutoProbeHit? {
        let endpoint = MoonlightEndpoint(address: host, httpPort: port)
        guard let info = await plainServerInfo(endpoint), !Task.isCancelled else { return nil }
        return AutoProbeHit(
            protocolKind: info.vendorKind == .punktfunk ? .punktfunk : .moonlight,
            softwareKind: info.vendorKind,
            address: host,
            port: info.externalPort ?? port,
            hostname: info.hostname.isEmpty ? host : info.hostname,
            macAddress: info.mac
        )
    }

    func fetchAppList(_ host: MoonlightHost) async -> [MoonlightApp]? {
        let reply = await gateway.getSecure(
            MoonlightUrls.appList(host.endpoint, uniqueId: uniqueIdProvider(), nonce: nonce()),
            hostId: host.id
        )
        guard reply.ok, let status = MoonlightXml.status(reply.body), status.ok else { return nil }
        return MoonlightXml.appList(reply.body)
    }

    func isPaired(_ host: MoonlightHost) async -> Bool {
        let reply = await gateway.getSecure(
            MoonlightUrls.serverInfo(host.endpoint, tls: true, uniqueId: uniqueIdProvider(), nonce: nonce()),
            hostId: host.id
        )
        guard reply.ok else { return false }
        return MoonlightXml.serverInfo(reply.body)?.paired == true
    }

    func fetchAppAsset(for host: MoonlightHost, appId: String) async -> Data? {
        let request = MoonlightUrls.appAsset(host.endpoint, appId: appId, uniqueId: uniqueIdProvider(), nonce: nonce())
        let reply = await gateway.getSecure(request, hostId: host.id)
        guard reply.ok, AppArtworkValidation.isValidImagePayload(reply.bodyData) else { return nil }
        return reply.bodyData
    }

    func cancelHostApp(_ host: MoonlightHost) async -> Bool {
        let reply = await gateway.getSecure(
            MoonlightUrls.cancel(host.endpoint, uniqueId: uniqueIdProvider(), nonce: nonce()),
            hostId: host.id
        )
        guard reply.ok, let status = MoonlightXml.status(reply.body) else { return false }
        return status.ok
    }

    private func probeOverMutualTls(
        _ host: MoonlightHost,
        holdsAPairing: Bool,
        epoch: Int,
        isForgotten: (String, Int) -> Bool,
        onTrustRevoked: (String) -> Void
    ) async -> MoonlightProbe {
        let secure = await gateway.getSecure(
            MoonlightUrls.serverInfo(host.endpoint, tls: true, uniqueId: uniqueIdProvider(), nonce: nonce()),
            hostId: host.id
        )
        if isForgotten(host.id, epoch) {
            return .forgotten
        }
        let untrusted: MoonlightTrustState = holdsAPairing ? .trustLost : .notPaired
        guard secure.ok, let info = MoonlightXml.serverInfo(secure.body) else {
            if holdsAPairing {
                onTrustRevoked(host.id)
            }
            return MoonlightProbe(trust: untrusted)
        }
        noteFacts(host.id, info)
        guard info.paired else {
            if holdsAPairing {
                onTrustRevoked(host.id)
            }
            return MoonlightProbe(trust: untrusted)
        }
        let apps = await fetchAppList(host)
        if isForgotten(host.id, epoch) {
            return .forgotten
        }
        markVerified(host.id)
        if let apps {
            hostApps[host.id] = apps
        }
        return MoonlightProbe(
            trust: .paired,
            apps: apps ?? [],
            appsFetched: apps != nil,
            appsFailed: apps == nil,
            currentGame: info.currentGame
        )
    }
}
