// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// Layer-3 non-`@Observable` coordinator owning D-101 / D-116 90 s cancellable
/// Wake-on-LAN / Wake-and-Play, PC Sleep, dual-protocol peer resolution, and
/// D-98 LAN host deduplication.
@MainActor
package final class WakeOnLanCoordinator {
    private let wakeStatesSource = StateSource<[String: PcWakePhase]>(initial: [:])
    private let network: NetworkStack
    private let quickSettings: StreamQuickSettingsStore
    private let wakeSender: any WakePacketSending
    private let ticker: any Ticker
    private let now: @MainActor () -> Date
    private var machine = WakeSessionMachine()
    private var inFlightMoonlightPolls: Set<String> = []
    private var observingDiscovery = false

    var onConnect: (@MainActor (_ pcId: String) -> Void)?
    var onPressPlayAppTile: (@MainActor (_ appId: String, _ pcId: String, _ cardStaysInView: Bool) -> Void)?

    package init(
        network: NetworkStack,
        quickSettings: StreamQuickSettingsStore,
        wakeSender: any WakePacketSending,
        ticker: any Ticker,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.network = network
        self.quickSettings = quickSettings
        self.wakeSender = wakeSender
        self.ticker = ticker
        self.now = now
    }

    var wakingPcIds: Set<String> {
        Set(wakeStatesSource.state.compactMap { $0.value.isWaking ? $0.key : nil })
    }

    func wakePhase(for pcId: String) -> PcWakePhase {
        wakeStatesSource.state[pcId] ?? .idle
    }

    func pcHasLearnedMac(for pcId: String) -> Bool {
        pcMacAddress(for: pcId) != nil
    }

    func pcPowerFacts(for pcId: String) -> PcPowerFacts {
        PcPowerFacts(
            hasLearnedMac: pcHasLearnedMac(for: pcId),
            wakePhase: wakePhase(for: pcId),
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
        startWake(pcId: pcId, queuedAppId: nil)
    }

    func wakeAndPlay(pcId: String, appId: String) {
        let effectiveId = resolveEffectivePcId(for: pcId)
        guard pcMacAddress(for: effectiveId) != nil else {
            onPressPlayAppTile?(appId, effectiveId, false)
            return
        }
        startWake(pcId: effectiveId, queuedAppId: appId)
    }

    func cancelWake(_ pcId: String) {
        inFlightMoonlightPolls.remove(pcId)
        let effects = machine.cancel(pcId: pcId)
        if !ConnectionHub.isMoonlight(pcId), network.wifi.connections[pcId]?.state == .linking {
            network.wifi.disconnect(id: pcId, suppressAutoReconnect: false)
        }
        publishStates()
        run(effects)
    }

    func forgetPc(_ pcId: String) {
        inFlightMoonlightPolls.remove(pcId)
        let effects = machine.forget(pcId: pcId)
        publishStates()
        run(effects)
    }

    func migratePcId(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        if inFlightMoonlightPolls.remove(oldId) != nil {
            inFlightMoonlightPolls.insert(newId)
        }
        machine.migrate(from: oldId, to: newId)
        publishStates()
    }

    func reconcileOnlineHosts() {
        for pcId in machine.trackedPcIds.sorted() where isHostOnline(pcId) {
            notifyPcOnline(pcId, attemptToken: nil)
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
        return isMl
            ? matchingSatelliteServerId(mac: peer.mac, ip: peer.ip) != nil
            : matchingMoonlightHostId(mac: peer.mac, ip: peer.ip) != nil
    }

    func deduplicatedDiscoveredHosts() -> [DeduplicatedHost] {
        var candidates: [DiscoveredHostCandidate] = []
        for server in network.wifi.discoveredServers {
            let paired = network.hub.summary(server.id)?.record == .paired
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

    // MARK: - Private Wake Loop

    private func startWake(pcId: String, queuedAppId: String?) {
        guard let mac = pcMacAddress(for: pcId) else { return }
        let lastIp = ConnectionHub.isMoonlight(pcId)
            ? network.moonlight.store.host(id: pcId)?.address
            : network.wifi.knownServer(pcId)?.ip
        let effects = machine.start(
            pcId: pcId,
            macAddress: mac,
            lastKnownIp: lastIp,
            queuedAppId: queuedAppId,
            now: now().timeIntervalSinceReferenceDate
        )
        publishStates()
        run(effects)
    }

    private func handleTick() {
        let effects = machine.tick(now: now().timeIntervalSinceReferenceDate)
        publishStates()
        run(effects)
    }

    private func notifyPcOnline(_ pcId: String, attemptToken: UInt64?) {
        let effects = machine.notifyOnline(pcId: pcId, attemptToken: attemptToken)
        publishStates()
        run(effects)
    }

    private func publishStates() {
        let next = machine.wakeStates
        if wakeStatesSource.state != next {
            wakeStatesSource.setState(next)
        }
        ensureDiscoveryObservation()
    }

    private func ensureDiscoveryObservation() {
        guard !observingDiscovery, !machine.trackedPcIds.isEmpty else { return }
        observingDiscovery = true
        observeTrackedHosts()
    }

    private func observeTrackedHosts() {
        let tracked = machine.trackedPcIds
        guard !tracked.isEmpty else {
            observingDiscovery = false
            return
        }
        withObservationTracking {
            _ = network.wifi.discoveredServers
            _ = network.moonlight.discoveredHosts
            _ = network.moonlight.probeAnsweredHostIds
            for pcId in tracked {
                _ = network.hub.summary(pcId)?.live
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                reconcileOnlineHosts()
                observeTrackedHosts()
            }
        }
    }

    private func run(_ effects: [WakeSessionEffect]) {
        for effect in effects {
            switch effect {
            case let .sendMagicPacket(_, macAddress, lastKnownIp, _):
                let sender = wakeSender
                Task { _ = await sender.sendMagicPacket(macAddress: macAddress, lastKnownIp: lastKnownIp) }
            case let .pollHost(pcId, attemptToken):
                pollHost(pcId: pcId, attemptToken: attemptToken)
            case let .hostAwoke(pcId, queuedAppId, _):
                if let queuedAppId {
                    onPressPlayAppTile?(queuedAppId, pcId, false)
                } else {
                    onConnect?(pcId)
                }
            case .startTicker:
                ticker.start(every: WakeSessionMachine.pollIntervalSeconds) { [weak self] in
                    self?.handleTick()
                }
            case .stopTicker:
                ticker.stop()
            }
        }
    }

    private func isHostOnline(_ pcId: String) -> Bool {
        if let live = network.hub.summary(pcId)?.live, live == .ready || live == .connected {
            return true
        }
        if ConnectionHub.isMoonlight(pcId) {
            return network.moonlight.isDiscovered(pcId) || network.moonlight.probeAnsweredHostIds.contains(pcId)
        }
        return network.wifi.isDiscovered(pcId)
    }

    private func pollHost(pcId: String, attemptToken: UInt64) {
        if isHostOnline(pcId) {
            notifyPcOnline(pcId, attemptToken: attemptToken)
            return
        }
        if ConnectionHub.isMoonlight(pcId) {
            pollMoonlightHost(pcId: pcId, attemptToken: attemptToken)
            return
        }
        pollSatelliteHost(pcId: pcId)
    }

    private func pollSatelliteHost(pcId: String) {
        guard let server = network.wifi.knownServer(pcId) else { return }
        if let existing = network.wifi.connections[pcId], existing.hasSession {
            return
        }
        network.wifi.connect(to: server, intent: .autoReconnect)
    }

    private func pollMoonlightHost(pcId: String, attemptToken: UInt64) {
        guard !inFlightMoonlightPolls.contains(pcId) else { return }
        inFlightMoonlightPolls.insert(pcId)
        Task { [weak self] in
            guard let self else { return }
            let answered = await network.moonlight.probeWakeReachability(pcId)
            inFlightMoonlightPolls.remove(pcId)
            if answered {
                notifyPcOnline(pcId, attemptToken: attemptToken)
            }
        }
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
        if let ip, !ip.isEmpty, ip == otherIp {
            return true
        }
        return false
    }
}
