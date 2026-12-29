// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Prefill fields for editing an existing connection's saved host and ports.
package struct ConnectionAddressInfo: Equatable {
    package let kind: ConnectionKind
    package let address: String
    package let udpPort: String

    package init(kind: ConnectionKind, address: String, udpPort: String) {
        self.kind = kind
        self.address = address
        self.udpPort = udpPort
    }
}

/// Custom connection sheet (`AddByAddressSheet`) facts and intents for both
/// Satellite (`host[:port]` + optional UDP port) and Moonlight (`host[:port]`).
package extension AppModel {

    /// Current saved host and ports for a remembered connection, for prefilling `Edit address`.
    func connectionAddressInfo(id: String) -> ConnectionAddressInfo? {
        if ConnectionHub.isMoonlight(id) {
            guard let host = network.moonlight.rememberedHost(id: id) else { return nil }
            let formatted = formatEditableAddress(
                host: host.address,
                port: Int(host.httpPort),
                defaultPort: Int(MoonlightProtocol.httpPort)
            )
            return ConnectionAddressInfo(kind: .moonlight, address: formatted, udpPort: "")
        }
        guard let server = network.wifi.rememberedServer(id: id)?.toDiscovered() ?? network.wifi.knownServer(id) else { return nil }
        let formatted = formatEditableAddress(host: server.ip, port: server.httpPort, defaultPort: defaultSatelliteClientPort)
        let udp = server.udpPort == defaultSatelliteUdpPort ? "" : String(server.udpPort)
        return ConnectionAddressInfo(kind: .satellite, address: formatted, udpPort: udp)
    }

    /// Updates a remembered Satellite or Moonlight connection's saved address and ports
    /// without corrupting pairing credentials or TLS pins. Returns the resulting connection id
    /// on success (migrating legacy satellite or Moonlight ids cleanly), or nil on invalid input/conflict.
    @discardableResult
    func updateConnectionAddress(id: String, address: String, udpPort: String = "") -> String? {
        if ConnectionHub.isMoonlight(id) {
            guard let normalized = moonlightAddress(from: address),
                  case let .valid(parsed) = parseHostAddress(normalized) else { return nil }
            let port = parsed.httpPort.map { UInt16(truncatingIfNeeded: $0) } ?? MoonlightProtocol.httpPort
            guard let nextId = network.moonlight.updateRememberedAddress(id: id, address: parsed.host, httpPort: port) else {
                return nil
            }
            if nextId != id {
                network.hub.migrateMoonlightHostId(from: id, to: nextId)
                pads.perPcEmulation.migrateConnection(from: id, to: nextId)
            }
            clearNotice(id)
            clearNotice(nextId)
            lastDesired = [:]
            refreshRouting()
            network.moonlight.retrySessions()
            return nextId
        }
        guard let manual = DiscoveredServer.manual(from: address, udpPortText: udpPort), let nextId = network.wifi.updateRememberedAddress(
            id: id,
            ip: manual.ip,
            httpPort: manual.httpPort,
            pairPort: manual.pairPort,
            udpPort: manual.udpPort
        ) else {
            return nil
        }
        if nextId != id {
            network.hub.migrateSatelliteId(from: id, to: nextId)
            pads.perPcEmulation.migrateConnection(from: id, to: nextId)
        }
        clearNotice(id)
        clearNotice(nextId)
        refreshRouting()
        return nextId
    }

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

    /// Records a one-shot Path A PIN carried from `dish://pair-relay` so once
    /// the user confirms Connect and `PairSheet` opens, the PIN submits automatically (`DRIFT-052`).
    func setPendingRelayPin(_ pin: String) {
        let trimmed = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingRelayPin = trimmed.isEmpty ? nil : trimmed
    }

    /// Cancels any in-flight Custom connection probe (Moonlight or Satellite) and
    /// clears transient progress so closing or swiping `AddByAddressSheet` never
    /// leaves a spinner running or opens `PairSheet` after dismissal.
    func cancelCustomConnection() {
        pendingRelayPin = nil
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
    func addByAddress(_ text: String, udpPort: String = "", prefillPin: String = "") -> Bool {
        guard let manual = DiscoveredServer.manual(from: text, udpPortText: udpPort) else { return false }
        cancelCustomConnection()
        setPendingRelayPin(prefillPin)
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

    /// Runs a `< 800 ms` parallel auto-probe (`D-98`) across Satellite,
    /// Moonlight/Sunshine/Apollo/Vibepollo/Wolf, and Punktfunk for a single
    /// `host[:port]` input (or honors an explicit `forcedProtocol` override),
    /// then connects or opens pairing on the detected protocol.
    func probeAndConnectHost(
        _ text: String,
        udpPort: String = "",
        forcedProtocol: HostProtocolKind? = nil
    ) async -> HostProtocolKind? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if forcedProtocol == .satellite {
            return addByAddress(trimmed, udpPort: udpPort) ? .satellite : nil
        }
        if forcedProtocol == .moonlight || forcedProtocol == .punktfunk {
            return connectCustomMoonlight(trimmed) ? forcedProtocol : nil
        }
        guard case let .valid(parsed) = parseHostAddress(trimmed) else { return nil }
        let host = parsed.host
        let explicitPort = parsed.httpPort.map { UInt16(truncatingIfNeeded: $0) }
        let prober = makeLiveHostAutoProbe()
        let result = await prober.probe(host: host, explicitPort: explicitPort)
        guard let winner = result.preferred else {
            return addByAddress(trimmed, udpPort: udpPort) ? .satellite : nil
        }
        switch winner.protocolKind {
        case .satellite:
            return addByAddress(trimmed, udpPort: udpPort) ? .satellite : nil
        case .moonlight, .punktfunk:
            return connectCustomMoonlight(trimmed) ? winner.protocolKind : nil
        }
    }

    private func makeLiveHostAutoProbe() -> HostAutoProbe {
        let http = network.wifi.http
        let moonlight = network.moonlight
        return HostAutoProbe(
            satelliteProbe: { host, port in
                let caps = await http.getCapabilities(ip: host, port: Int(port))
                guard caps.reachable else { return nil }
                return AutoProbeHit(
                    protocolKind: .satellite,
                    softwareKind: .satellite,
                    address: host,
                    port: port,
                    hostname: host
                )
            },
            moonlightProbe: { host, port in
                await moonlight.probeEndpoint(host: host, port: port)
            }
        )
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

private func formatEditableAddress(host: String, port: Int, defaultPort: Int) -> String {
    let displayHost = (host.contains(":") && !host.hasPrefix("[")) ? "[\(host)]" : host
    guard port != defaultPort else { return displayHost }
    return "\(displayHost):\(port)"
}
