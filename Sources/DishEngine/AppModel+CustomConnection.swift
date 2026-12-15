// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Custom connection sheet (`AddByAddressSheet`) facts and intents for both
/// Satellite (`host[:port]` + optional UDP port) and Moonlight (`host[:port]`).
package extension AppModel {

    /// The PC typed by its address: whether the pool reaches for it now, and
    /// what the attempt left.
    internal var addedByAddressFact: AddedByAddressFact? {
        guard let server = addedByAddress else { return nil }
        let live = poolLive(server.id)
        return AddedByAddressFact(
            id: server.id,
            reaching: live == .connecting,
            failure: attemptNotice(attemptNotices.state[server.id], live: live),
            completed: customSatelliteCompleted
        )
    }

    internal var addedMoonlightByAddressFact: AddedMoonlightByAddressFact? {
        guard let address = customMoonlightAddress else { return nil }
        return AddedMoonlightByAddressFact(
            hostId: customMoonlightHostId,
            address: address,
            connecting: addingCustomMoonlight,
            notAnswered: customMoonlightErrorAddress == address,
            completed: customMoonlightCompleted
        )
    }

    /// The address sheet appearing: the last attempt's failure is not this one's.
    internal func clearAddedByAddressNotice() {
        customMoonlightErrorAddress = nil
        clearCustomConnectionCompletion()
        guard let id = addedByAddress?.id else { return }
        clearNotice(id)
    }

    internal func clearCustomConnectionCompletion() {
        pendingCustomSatelliteId = nil
        customSatelliteCompleted = false
        customMoonlightCompleted = false
    }

    /// Cancels any in-flight Custom connection probe (Moonlight or Satellite) and
    /// clears transient progress so closing or swiping `AddByAddressSheet` never
    /// leaves a spinner running or opens `PairSheet` after dismissal.
    func cancelCustomConnection() {
        customMoonlightTask?.cancel()
        customMoonlightTask = nil
        addingCustomMoonlight = false
        customMoonlightErrorAddress = nil
        pendingSetupCustomMoonlight = false
        if let pendingId = pendingSetupCustomConnectionId,
           pendingId != pairingTarget?.id,
           pendingId != moonlightPairingTargetId
        {
            pendingSetupCustomConnectionId = nil
        }
        if let satelliteId = pendingCustomSatelliteId {
            pendingCustomSatelliteId = nil
            stopReaching(satelliteId)
            if let conn = network.wifi.get(satelliteId) {
                if conn.state == .linking {
                    network.wifi.disconnect(id: satelliteId)
                }
            } else {
                network.wifi.cancelConnectTask(satelliteId)
            }
        }
        clearCustomConnectionCompletion()
    }

    internal func resolvePendingCustomSatellite() {
        guard let pendingId = pendingCustomSatelliteId,
              let conn = network.wifi.get(pendingId),
              conn.state == .live else { return }
        pendingCustomSatelliteId = nil
        customSatelliteCompleted = true
        advanceSetupFromCustomConnection(id: pendingId, kind: .satellite)
    }

    /// A PC typed by unified `host[:port]` (IPv4, DNS/mDNS, or bracketed IPv6)
    /// plus an optional custom UDP port (D-68). False when the text is invalid.
    @discardableResult
    func addByAddress(_ text: String, udpPort: String = "") -> Bool {
        guard let manual = DiscoveredServer.manual(from: text, udpPortText: udpPort) else { return false }
        cancelCustomConnection()
        let server = existingRememberedServer(matching: manual) ?? manual
        clearNotice(server.id)
        addedByAddress = server
        customSatelliteCompleted = false
        if network.wifi.get(server.id)?.state == .live {
            pendingCustomSatelliteId = nil
            stopReaching(server.id)
            network.wifi.connect(to: server)
            customSatelliteCompleted = true
            advanceSetupFromCustomConnection(id: server.id, kind: .satellite)
            return true
        }
        if isOnSetupDestinationStep {
            pendingSetupCustomConnectionId = server.id
        }
        pendingCustomSatelliteId = server.id
        startReaching(server.id)
        network.wifi.connect(to: server)
        return true
    }

    private func existingRememberedServer(matching manual: DiscoveredServer) -> DiscoveredServer? {
        if let pooled = network.wifi.connections.values.first(where: { conn in
            conn.server.ip == manual.ip
                && conn.server.httpPort == manual.httpPort
                && conn.server.udpPort == manual.udpPort
                && network.wifi.remembered().contains(where: { $0.id == conn.id })
        }) {
            return pooled.server
        }
        return network.wifi.remembered().first {
            $0.ip == manual.ip && $0.httpPort == manual.httpPort && $0.udpPort == manual.udpPort
        }?.toDiscovered()
    }

    /// Connects a Moonlight host by `host[:port]` from the unified `Custom connection`
    /// sheet. Probes `/serverinfo`; opens pairing when unpaired, dismisses when paired,
    /// or surfaces reach error.
    @discardableResult
    func connectCustomMoonlight(_ text: String) -> Bool {
        guard let address = moonlightAddress(from: text), case .valid = parseHostAddress(address) else { return false }
        cancelCustomConnection()
        pendingSetupCustomMoonlight = isOnSetupDestinationStep
        customMoonlightAddress = address
        customMoonlightHostId = nil
        customMoonlightErrorAddress = nil
        customMoonlightCompleted = false
        addingCustomMoonlight = true
        let moonlight = network.moonlight
        customMoonlightTask = Task { @MainActor [weak self] in
            let host = await moonlight.addManualHostOutcome(address)
            guard let self, !Task.isCancelled else { return }
            let initiatedFromSetup = pendingSetupCustomMoonlight
            pendingSetupCustomMoonlight = false
            customMoonlightTask = nil
            addingCustomMoonlight = false
            guard let host else {
                customMoonlightErrorAddress = address
                return
            }
            customMoonlightHostId = host.id
            if network.moonlight.rememberedHosts.contains(where: { $0.id == host.id && $0.paired }) {
                customMoonlightCompleted = true
                if initiatedFromSetup {
                    advanceSetupFromCustomConnection(id: host.id, kind: .moonlight)
                }
            } else {
                if initiatedFromSetup {
                    pendingSetupCustomConnectionId = host.id
                }
                beginPairing(serverId: host.id)
            }
        }
        return true
    }
}
