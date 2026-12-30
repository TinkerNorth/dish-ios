// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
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

/// Layer-3 non-`@Observable` coordinator owning Custom Connection (`AddByAddressSheet`)
/// Satellite/Moonlight manual add, parallel `< 800 ms` `HostAutoProbe`, address editing
/// & migration, and setup custom-host completion tracking.
@MainActor
package final class CustomConnectionCoordinator {
    struct CustomState: Equatable {
        var addedByAddress: DiscoveredServer?
        var customSatelliteCompleted = false
        var customMoonlightAddress: String?
        var customMoonlightHostId: String?
        var addingCustomMoonlight = false
        var customMoonlightErrorAddress: String?
        var customMoonlightCompleted = false
    }

    let stateSource = StateSource<CustomState>(initial: CustomState())

    private let network: NetworkStack
    private let pads: ControllerStack
    private let connections: ConnectionsCoordinator
    private let pairing: PairingCoordinator
    private let pasteboard: any Pasteboard
    private var pendingCustomSatelliteId: String?
    private var customMoonlightTask: Task<Void, Never>?
    private var pendingSetupCustomConnectionId: String?
    private var pendingSetupCustomMoonlight = false
    private var hooks = Hooks()

    struct Hooks {
        var isOnSetupDestinationStep: (@MainActor () -> Bool)?
        var onAdvanceSetup: (@MainActor (String, ConnectionKind) -> Void)?
        var onClearLastDesired: (@MainActor () -> Void)?
        var onRefreshRouting: (@MainActor () -> Void)?
    }

    package init(
        network: NetworkStack,
        pads: ControllerStack,
        connections: ConnectionsCoordinator,
        pairing: PairingCoordinator,
        pasteboard: any Pasteboard
    ) {
        self.network = network
        self.pads = pads
        self.connections = connections
        self.pairing = pairing
        self.pasteboard = pasteboard
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
    }

    var resolvedCustomHostId: String? {
        stateSource.state.addedByAddress?.id ?? stateSource.state.customMoonlightHostId
    }

    var hasCustomMoonlightTaskForTesting: Bool {
        customMoonlightTask != nil
    }

    func copyAddress(of id: String) {
        guard let info = connectionAddressInfo(id: id) else { return }
        pasteboard.copy(info.address)
    }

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
        guard let server = network.wifi.rememberedServer(id: id)?.toDiscovered() ?? network.wifi.knownServer(id) else {
            return nil
        }
        let formatted = formatEditableAddress(host: server.ip, port: server.httpPort, defaultPort: defaultSatelliteClientPort)
        let udp = server.udpPort == defaultSatelliteUdpPort ? "" : String(server.udpPort)
        return ConnectionAddressInfo(kind: .satellite, address: formatted, udpPort: udp)
    }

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
            connections.clearNotice(id)
            connections.clearNotice(nextId)
            hooks.onClearLastDesired?()
            hooks.onRefreshRouting?()
            network.moonlight.retrySessions()
            return nextId
        }
        guard let manual = DiscoveredServer.manual(from: address, udpPortText: udpPort),
              let nextId = network.wifi.updateRememberedAddress(
                  id: id,
                  ip: manual.ip,
                  httpPort: manual.httpPort,
                  pairPort: manual.pairPort,
                  udpPort: manual.udpPort
              ) else
        {
            return nil
        }
        if nextId != id {
            network.hub.migrateSatelliteId(from: id, to: nextId)
            pads.perPcEmulation.migrateConnection(from: id, to: nextId)
        }
        connections.clearNotice(id)
        connections.clearNotice(nextId)
        hooks.onRefreshRouting?()
        return nextId
    }

    var addedByAddressFact: AddedByAddressFact? {
        guard let server = stateSource.state.addedByAddress else { return nil }
        let live = connections.poolLive(server.id)
        return AddedByAddressFact(
            id: server.id,
            reaching: live == .connecting,
            failure: attemptNotice(connections.attemptNotices.state[server.id], live: live),
            completed: stateSource.state.customSatelliteCompleted
        )
    }

    var addedMoonlightByAddressFact: AddedMoonlightByAddressFact? {
        let st = stateSource.state
        guard let address = st.customMoonlightAddress else { return nil }
        return AddedMoonlightByAddressFact(
            hostId: st.customMoonlightHostId,
            address: address,
            connecting: st.addingCustomMoonlight,
            notAnswered: st.customMoonlightErrorAddress == address,
            completed: st.customMoonlightCompleted
        )
    }

    func clearAddedByAddressNotice() {
        stateSource.updateState { st in
            var copy = st
            copy.customMoonlightErrorAddress = nil
            copy.customSatelliteCompleted = false
            copy.customMoonlightCompleted = false
            return copy
        }
        pendingCustomSatelliteId = nil
        if let id = stateSource.state.addedByAddress?.id {
            connections.clearNotice(id)
        }
    }

    func clearPendingSetupTracking() {
        pendingSetupCustomConnectionId = nil
        pendingSetupCustomMoonlight = false
    }

    func handleSatellitePairingStarted(for serverId: String) {
        guard pendingCustomSatelliteId == serverId else { return }
        pendingCustomSatelliteId = nil
        stateSource.updateState { st in
            var copy = st
            copy.customSatelliteCompleted = false
            return copy
        }
    }

    func handleAttemptFailed(for id: String) {
        if pendingCustomSatelliteId == id {
            pendingCustomSatelliteId = nil
            stateSource.updateState { st in
                var copy = st
                copy.customSatelliteCompleted = false
                return copy
            }
        }
        if pendingSetupCustomConnectionId == id {
            pendingSetupCustomConnectionId = nil
        }
    }

    func handlePairingCancelled(for serverId: String) {
        if pendingSetupCustomConnectionId == serverId {
            pendingSetupCustomConnectionId = nil
        }
    }

    func handleMoonlightPaired(hostId: String) {
        guard pendingSetupCustomConnectionId == hostId else { return }
        hooks.onAdvanceSetup?(hostId, .moonlight)
    }

    func resolvePendingCustomSatellites() {
        if let pendingId = pendingCustomSatelliteId,
           let conn = network.wifi.get(pendingId),
           conn.state == .live
        {
            pendingCustomSatelliteId = nil
            stateSource.updateState { st in
                var copy = st
                copy.customSatelliteCompleted = true
                return copy
            }
            hooks.onAdvanceSetup?(pendingId, .satellite)
        }
        if let setupId = pendingSetupCustomConnectionId,
           !ConnectionHub.isMoonlight(setupId),
           let conn = network.wifi.get(setupId),
           conn.state == .live
        {
            hooks.onAdvanceSetup?(setupId, .satellite)
        }
    }

    func cancelCustomConnection() {
        pairing.clearPendingRelayPin()
        customMoonlightTask?.cancel()
        customMoonlightTask = nil
        pendingSetupCustomMoonlight = false
        if let pendingId = pendingSetupCustomConnectionId,
           pendingId != pairing.pairingTarget?.id,
           pendingId != pairing.moonlightPairingTargetId
        {
            pendingSetupCustomConnectionId = nil
        }
        if let satelliteId = pendingCustomSatelliteId {
            pendingCustomSatelliteId = nil
            connections.stopReaching(satelliteId)
            if let conn = network.wifi.get(satelliteId) {
                if conn.state == .linking {
                    network.wifi.disconnect(id: satelliteId)
                }
            } else {
                network.wifi.cancelConnectTask(satelliteId)
            }
        }
        stateSource.updateState { st in
            var copy = st
            copy.addingCustomMoonlight = false
            copy.customMoonlightErrorAddress = nil
            copy.customSatelliteCompleted = false
            copy.customMoonlightCompleted = false
            return copy
        }
    }

    @discardableResult
    func addByAddress(_ text: String, udpPort: String = "", prefillPin: String = "") -> Bool {
        guard let manual = DiscoveredServer.manual(from: text, udpPortText: udpPort) else { return false }
        cancelCustomConnection()
        pairing.setPendingRelayPin(prefillPin)
        let server = existingRememberedServer(matching: manual) ?? manual
        connections.clearNotice(server.id)
        let alreadyLive = network.wifi.get(server.id)?.state == .live
        stateSource.updateState { st in
            var copy = st
            copy.addedByAddress = server
            copy.customSatelliteCompleted = alreadyLive
            return copy
        }
        if alreadyLive {
            pendingCustomSatelliteId = nil
            connections.stopReaching(server.id)
            network.wifi.connect(to: server)
            hooks.onAdvanceSetup?(server.id, .satellite)
            return true
        }
        if hooks.isOnSetupDestinationStep?() == true {
            pendingSetupCustomConnectionId = server.id
        }
        pendingCustomSatelliteId = server.id
        connections.startReaching(server.id)
        network.wifi.connect(to: server)
        return true
    }
}

extension CustomConnectionCoordinator {
    @discardableResult
    func probeAndConnectHost(address: String, udpPort: String = "", prefillPin: String = "") -> Bool {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if addByAddress(trimmed, udpPort: udpPort, prefillPin: prefillPin) {
            return true
        }
        return connectCustomMoonlight(trimmed)
    }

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
        let result = await makeLiveHostAutoProbe().probe(host: host, explicitPort: explicitPort)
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

    @discardableResult
    func connectCustomMoonlight(_ text: String) -> Bool {
        guard let address = moonlightAddress(from: text), case .valid = parseHostAddress(address) else { return false }
        cancelCustomConnection()
        pendingSetupCustomMoonlight = hooks.isOnSetupDestinationStep?() ?? false
        stateSource.updateState { st in
            var copy = st
            copy.customMoonlightAddress = address
            copy.customMoonlightHostId = nil
            copy.customMoonlightErrorAddress = nil
            copy.customMoonlightCompleted = false
            copy.addingCustomMoonlight = true
            return copy
        }
        let moonlight = network.moonlight
        customMoonlightTask = Task { @MainActor [weak self] in
            let host = await moonlight.addManualHostOutcome(address)
            guard let self, !Task.isCancelled else { return }
            let initiatedFromSetup = pendingSetupCustomMoonlight
            pendingSetupCustomMoonlight = false
            customMoonlightTask = nil
            finishCustomMoonlightAdd(host: host, address: address, initiatedFromSetup: initiatedFromSetup)
        }
        return true
    }

    private func finishCustomMoonlightAdd(host: MoonlightHost?, address: String, initiatedFromSetup: Bool) {
        guard let host else {
            stateSource.updateState { st in
                var copy = st
                copy.addingCustomMoonlight = false
                copy.customMoonlightErrorAddress = address
                return copy
            }
            return
        }
        let paired = network.moonlight.rememberedHosts.contains { $0.id == host.id && $0.paired }
        stateSource.updateState { st in
            var copy = st
            copy.addingCustomMoonlight = false
            copy.customMoonlightHostId = host.id
            copy.customMoonlightCompleted = paired
            return copy
        }
        if paired {
            if initiatedFromSetup {
                hooks.onAdvanceSetup?(host.id, .moonlight)
            }
        } else {
            if initiatedFromSetup {
                pendingSetupCustomConnectionId = host.id
            }
            pairing.beginPairing(serverId: host.id)
        }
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
}

private func formatEditableAddress(host: String, port: Int, defaultPort: Int) -> String {
    let displayHost = (host.contains(":") && !host.hasPrefix("[")) ? "[\(host)]" : host
    guard port != defaultPort else { return displayHost }
    return "\(displayHost):\(port)"
}
