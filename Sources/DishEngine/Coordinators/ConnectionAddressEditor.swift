// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Layer-3 non-`@Observable` coordinator of a saved connection's address:
/// what its row offers to copy or edit, and the move of its bindings and
/// remembered emulation when an edit gives the connection another id.
@MainActor
package final class ConnectionAddressEditor {
    private let network: NetworkStack
    private let pads: ControllerStack
    private let connections: ConnectionsCoordinator
    private let routes: PadRoutingCoordinator
    private let pasteboard: any Pasteboard

    var onConnectionIdMigrated: (@MainActor (_ oldId: String, _ newId: String) -> Void)?

    package init(
        network: NetworkStack,
        pads: ControllerStack,
        connections: ConnectionsCoordinator,
        routes: PadRoutingCoordinator,
        pasteboard: any Pasteboard
    ) {
        self.network = network
        self.pads = pads
        self.connections = connections
        self.routes = routes
        self.pasteboard = pasteboard
    }

    func copyAddress(of id: String) {
        guard let info = info(id: id) else { return }
        pasteboard.copy(info.address)
    }

    func info(id: String) -> ConnectionAddressInfo? {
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

    /// The connection's id after the edit; nil when the address cannot be taken.
    @discardableResult
    func update(id: String, address: String, udpPort: String = "") -> String? {
        ConnectionHub.isMoonlight(id)
            ? updateMoonlight(id: id, address: address)
            : updateSatellite(id: id, address: address, udpPort: udpPort)
    }

    private func updateMoonlight(id: String, address: String) -> String? {
        guard let normalized = moonlightAddress(from: address),
              case let .valid(parsed) = parseHostAddress(normalized) else { return nil }
        let port = parsed.httpPort.map { UInt16(truncatingIfNeeded: $0) } ?? MoonlightProtocol.httpPort
        guard let nextId = network.moonlight.updateRememberedAddress(id: id, address: parsed.host, httpPort: port) else {
            return nil
        }
        if nextId != id {
            network.hub.migrateMoonlightHostId(from: id, to: nextId)
            pads.perPcEmulation.migrateConnection(from: id, to: nextId)
            onConnectionIdMigrated?(id, nextId)
        }
        connections.clearNotice(id)
        connections.clearNotice(nextId)
        routes.forgetMoonlightDesire()
        routes.refresh()
        network.moonlight.retrySessions()
        return nextId
    }

    private func updateSatellite(id: String, address: String, udpPort: String) -> String? {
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
            onConnectionIdMigrated?(id, nextId)
        }
        connections.clearNotice(id)
        connections.clearNotice(nextId)
        routes.refresh()
        return nextId
    }
}
