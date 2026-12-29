// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Narrow per-PC power & dual-protocol capabilities bundle for detail pages.
package struct PcPowerFacts: Equatable {
    package let hasLearnedMac: Bool
    package let isWaking: Bool
    package let hasDualProtocolPeer: Bool

    package init(hasLearnedMac: Bool = false, isWaking: Bool = false, hasDualProtocolPeer: Bool = false) {
        self.hasLearnedMac = hasLearnedMac
        self.isWaking = isWaking
        self.hasDualProtocolPeer = hasDualProtocolPeer
    }
}

/// Layer-3 non-`@Observable` coordinator owning D-101 Wake-on-LAN / Wake-and-Play,
/// PC Sleep, dual-protocol peer resolution, and D-98 LAN host deduplication.
@MainActor
package final class WakeOnLanCoordinator {
    let wakingPcIdsSource = StateSource<Set<String>>(initial: [])

    private let network: NetworkStack
    private let quickSettings: StreamQuickSettingsStore
    private let wakeSender: any WakePacketSending

    var onConnect: (@MainActor (_ pcId: String) -> Void)?
    var onPressPlayAppTile: (@MainActor (_ appId: String, _ pcId: String, _ cardStaysInView: Bool) -> Void)?

    package init(
        network: NetworkStack,
        quickSettings: StreamQuickSettingsStore,
        wakeSender: any WakePacketSending = LiveWakePacketSender()
    ) {
        self.network = network
        self.quickSettings = quickSettings
        self.wakeSender = wakeSender
    }

    var wakingPcIds: Set<String> {
        wakingPcIdsSource.state
    }

    func isWakingPc(_ pcId: String) -> Bool {
        wakingPcIdsSource.state.contains(pcId)
    }

    func pcHasLearnedMac(for pcId: String) -> Bool {
        pcMacAddress(for: pcId) != nil
    }

    func pcPowerFacts(for pcId: String) -> PcPowerFacts {
        PcPowerFacts(
            hasLearnedMac: pcHasLearnedMac(for: pcId),
            isWaking: isWakingPc(pcId),
            hasDualProtocolPeer: hasDualProtocolPeer(for: pcId)
        )
    }

    func pcMacAddress(for pcId: String) -> String? {
        if ConnectionHub.isMoonlight(pcId) {
            return network.moonlight.store.host(id: pcId)?.macAddress
                ?? network.moonlight.discoveredHosts.first(where: { $0.id == pcId })?.macAddress
        }
        return network.wifi.knownServer(pcId)?.macAddress
    }

    func wakePc(_ pcId: String) {
        guard let mac = pcMacAddress(for: pcId) else { return }
        let lastIp = ConnectionHub.isMoonlight(pcId)
            ? network.moonlight.store.host(id: pcId)?.address
            : network.wifi.knownServer(pcId)?.ip
        wakingPcIdsSource.updateState { $0.union([pcId]) }
        let sender = wakeSender
        Task { [weak self] in
            let awake = await sender.wakeAndWait(macAddress: mac, lastKnownIp: lastIp) { [weak self] in
                await MainActor.run {
                    guard let self, let summary = self.network.hub.summary(pcId) else { return false }
                    return summary.live == .ready || summary.live == .connected
                }
            }
            self?.wakingPcIdsSource.updateState { $0.subtracting([pcId]) }
            if awake {
                self?.onConnect?(pcId)
            }
        }
    }

    func wakeAndPlay(pcId: String, appId: String) {
        let effectiveId = resolveEffectivePcId(for: pcId)
        guard let mac = pcMacAddress(for: effectiveId) else {
            onPressPlayAppTile?(appId, effectiveId, false)
            return
        }
        let lastIp = ConnectionHub.isMoonlight(effectiveId)
            ? network.moonlight.store.host(id: effectiveId)?.address
            : network.wifi.knownServer(effectiveId)?.ip
        wakingPcIdsSource.updateState { $0.union([effectiveId]) }
        let sender = wakeSender
        Task { [weak self] in
            let awake = await sender.wakeAndWait(macAddress: mac, lastKnownIp: lastIp) { [weak self] in
                await MainActor.run {
                    guard let self else { return false }
                    let live = self.network.hub.summary(effectiveId)?.live
                    return live == .ready || live == .connected
                }
            }
            self?.wakingPcIdsSource.updateState { $0.subtracting([effectiveId]) }
            if awake {
                self?.onPressPlayAppTile?(appId, effectiveId, false)
            }
        }
    }

    func sleepPc(_ pcId: String) {
        guard !ConnectionHub.isMoonlight(pcId),
              let server = network.wifi.knownServer(pcId) else { return }
        let proof = network.wifi.proofFor(pcId)
        guard !proof.isEmpty else { return }
        let http = network.wifi.http
        let deviceId = network.wifi.deviceId
        Task {
            _ = await http.postHostSleep(ip: server.ip, port: server.httpPort, deviceId: deviceId, hmacProof: proof)
        }
    }

    func resolveEffectivePcId(for pcId: String) -> String {
        guard let preferred = quickSettings.settings(for: pcId).preferredProtocol else { return pcId }
        let isCurrentlyMoonlight = ConnectionHub.isMoonlight(pcId)
        if (preferred == .moonlight && isCurrentlyMoonlight) || (preferred == .satellite && !isCurrentlyMoonlight) {
            return pcId
        }
        let peer = peerAddress(for: pcId, isMoonlight: isCurrentlyMoonlight)
        if preferred == .moonlight {
            return matchingMoonlightHostId(mac: peer.mac, ip: peer.ip) ?? pcId
        }
        return matchingSatelliteServerId(mac: peer.mac, ip: peer.ip) ?? pcId
    }

    func hasDualProtocolPeer(for pcId: String) -> Bool {
        let isMl = ConnectionHub.isMoonlight(pcId)
        let peer = peerAddress(for: pcId, isMoonlight: isMl)
        if isMl {
            return matchingSatelliteServerId(mac: peer.mac, ip: peer.ip) != nil
        }
        return matchingMoonlightHostId(mac: peer.mac, ip: peer.ip) != nil
    }

    func deduplicatedDiscoveredHosts() -> [DeduplicatedHost] {
        var candidates: [DiscoveredHostCandidate] = []
        for server in network.wifi.discoveredServers {
            let paired = network.wifi.rememberedServers.contains { $0.id == server.id }
            candidates.append(DiscoveredHostCandidate(
                id: server.id,
                name: server.name,
                ip: server.ip,
                macAddress: server.macAddress,
                protocolKind: .satellite,
                softwareKind: .satellite,
                paired: paired,
                preferredOverride: quickSettings.settings(for: server.id).preferredProtocol
            ))
        }
        for host in network.moonlight.discoveredHosts {
            let paired = network.moonlight.store.host(id: host.id)?.paired == true
            candidates.append(DiscoveredHostCandidate(
                id: host.id,
                name: host.name,
                ip: host.address,
                macAddress: host.macAddress,
                protocolKind: .moonlight,
                softwareKind: host.vendorKind,
                paired: paired,
                preferredOverride: quickSettings.settings(for: host.id).preferredProtocol
            ))
        }
        return deduplicateDiscoveredHosts(candidates)
    }

    private func peerAddress(for pcId: String, isMoonlight: Bool) -> (mac: String?, ip: String?) {
        let mac = pcMacAddress(for: pcId)
        let ip = isMoonlight ? network.moonlight.store.host(id: pcId)?.address : network.wifi.knownServer(pcId)?.ip
        return (mac, ip)
    }

    private func matchingMoonlightHostId(mac: String?, ip: String?) -> String? {
        network.moonlight.store.hosts().first { host in
            host.paired && addressesMatch(mac: mac, ip: ip, otherMac: host.macAddress, otherIp: host.address)
        }?.id
    }

    private func matchingSatelliteServerId(mac: String?, ip: String?) -> String? {
        network.wifi.rememberedServers.first { server in
            addressesMatch(mac: mac, ip: ip, otherMac: server.macAddress, otherIp: server.ip)
        }?.id
    }

    private func addressesMatch(mac: String?, ip: String?, otherMac: String?, otherIp: String?) -> Bool {
        if let mac, mac == otherMac {
            return true
        }
        if let ip, ip == otherIp {
            return true
        }
        return false
    }
}
