// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

/// Which way a satellite reached this iPhone: the Bonjour browse, or an
/// address the user typed. dish-mac's legacy UDP beacon needs the multicast
/// entitlement here, so it is not a source (Tests/PARITY.md).
package enum DiscoverySource: String, Codable, Hashable {
    case mdns
    /// Typed in by the user (`DiscoveredServer.manual`): the way in when the
    /// Local Network permission is off or the LAN drops multicast.
    case manual
}

/// A satellite as discovery or the user found it. `id` is the stable key the
/// pool, the store and the bindings use (contract §Identity).
package struct DiscoveredServer: Codable, Hashable, Identifiable {
    package var name = ""
    package var ip = ""
    package var udpPort = defaultSatelliteUdpPort
    /// The HTTPS client API port (TLS, self-signed); pairing and the session
    /// routes share it, and mDNS advertises it under both `pair` and `http`.
    package var pairPort = defaultSatelliteClientPort
    package var httpPort = defaultSatelliteClientPort
    /// The satellite's stable per-install identity from the TXT `mid`; empty
    /// for one that predates it.
    package var machineId = ""
    /// Zero-config learned MAC address (`AA:BB:CC:DD:EE:FF`) from mDNS `mac=` or `/api/host`.
    package var macAddress: String?
    /// Not a wire field; kept out of `CodingKeys`.
    package var source: DiscoverySource = .mdns

    /// `mid:<machineId>`, which survives a DHCP move; `wifi:<ip>:<udpPort>`
    /// for a satellite that never advertised one.
    package var id: String {
        machineId.isEmpty ? "wifi:\(ip):\(udpPort)" : "mid:\(machineId)"
    }

    package init(
        name: String = "",
        ip: String = "",
        udpPort: Int = defaultSatelliteUdpPort,
        pairPort: Int = defaultSatelliteClientPort,
        httpPort: Int = defaultSatelliteClientPort,
        machineId: String = "",
        macAddress: String? = nil,
        source: DiscoverySource = .mdns
    ) {
        self.name = name
        self.ip = ip
        self.udpPort = udpPort
        self.pairPort = pairPort
        self.httpPort = httpPort
        self.machineId = machineId
        self.macAddress = normalizeMacAddress(macAddress)
        self.source = source
    }

    private enum CodingKeys: String, CodingKey {
        case name, ip, udpPort, pairPort, httpPort, machineId, macAddress
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        ip = try container.decodeIfPresent(String.self, forKey: .ip) ?? ""
        udpPort = try container.decodeIfPresent(Int.self, forKey: .udpPort) ?? defaultSatelliteUdpPort
        pairPort = try container.decodeIfPresent(Int.self, forKey: .pairPort) ?? defaultSatelliteClientPort
        httpPort = try container.decodeIfPresent(Int.self, forKey: .httpPort) ?? defaultSatelliteClientPort
        machineId = try container.decodeIfPresent(String.self, forKey: .machineId) ?? ""
        macAddress = try normalizeMacAddress(container.decodeIfPresent(String.self, forKey: .macAddress))
    }

    /// An address the user typed: unified single-field `host[:port]` supporting
    /// IPv4 literals, DNS/mDNS hostnames, and bracketed IPv6 literals, plus an
    /// optional custom UDP port (D-68).
    package static func manual(from input: String, udpPortText: String = "") -> DiscoveredServer? {
        guard case let .valid(parsed) = parseHostAddress(input, udpPortText: udpPortText) else { return nil }
        let httpPort = parsed.httpPort ?? defaultSatelliteClientPort
        let udpPort = parsed.udpPort ?? defaultSatelliteUdpPort
        return DiscoveredServer(
            ip: parsed.host,
            udpPort: udpPort,
            pairPort: httpPort,
            httpPort: httpPort,
            source: .manual
        )
    }
}

/// The satellite's data-plane port when discovery names none.
package let defaultSatelliteUdpPort = 9876

/// The satellite's HTTPS client API port when discovery names none.
package let defaultSatelliteClientPort = 9443

/// Whether `host` reads as a dotted-quad IPv4 address, as `inet_pton` reads one.
func isIPv4Literal(_ host: String) -> Bool {
    var address = in_addr()
    return !host.isEmpty && host.withCString { inet_pton(AF_INET, $0, &address) } == 1
}

/// A satellite this iPhone paired with, as the store keeps it.
package struct RememberedWifi: Codable, Hashable, Identifiable {
    package let id: String
    var name: String
    var ip: String
    var udpPort: Int
    var pairPort: Int
    var httpPort: Int
    /// The satellite's machine id, so a row that changes address keeps its identity.
    var machineId: String
    /// Learned MAC address (`AA:BB:CC:DD:EE:FF`) for zero-config Wake-on-LAN.
    var macAddress: String?

    init(
        id: String,
        name: String,
        ip: String,
        udpPort: Int,
        pairPort: Int,
        httpPort: Int,
        machineId: String = "",
        macAddress: String? = nil
    ) {
        self.id = id
        self.name = name
        self.ip = ip
        self.udpPort = udpPort
        self.pairPort = pairPort
        self.httpPort = httpPort
        self.machineId = machineId
        self.macAddress = normalizeMacAddress(macAddress)
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        ip = try container.decode(String.self, forKey: .ip)
        udpPort = try container.decode(Int.self, forKey: .udpPort)
        pairPort = try container.decode(Int.self, forKey: .pairPort)
        httpPort = try container.decode(Int.self, forKey: .httpPort)
        machineId = try container.decodeIfPresent(String.self, forKey: .machineId) ?? ""
        macAddress = try normalizeMacAddress(container.decodeIfPresent(String.self, forKey: .macAddress))
    }

    package func toDiscovered() -> DiscoveredServer {
        DiscoveredServer(
            name: name,
            ip: ip,
            udpPort: udpPort,
            pairPort: pairPort,
            httpPort: httpPort,
            machineId: machineId,
            macAddress: macAddress
        )
    }
}

/// Persisted trust standing of a PC on this device, separate from transient
/// liveness so section placement and Play-card wake eligibility never depend on
/// the current connection chip (`X-11`).
package enum PairingRecord: Equatable, Hashable, Sendable {
    /// Holds pairing trust with this device.
    case paired
    /// Previously paired, then explicitly refused by the PC (`Needs pairing`).
    case refused
    /// Never paired on this device (or cleared by backup restore), never refused.
    case unpaired
}

/// Where one connection stands, as the rows read it.
package enum LinkState: Equatable {
    /// Seen on the network without a pairing on this device (never refused).
    case found
    /// Previously paired, and the PC refused this device: the next tap pairs again.
    case stale
    /// Remembered, not heard on the network now.
    case saved
    /// Paired and heard on the network, no session.
    case ready
    case connecting
    case connected
    /// Live, but the heartbeat acks falter, or the session died and a silent
    /// retry is pending.
    case unstable
}

/// One row of the connections the hub aggregates: a remembered or pooled
/// satellite with its state, its latency and the pads bound to it.
package struct ConnectionSummary: Identifiable, Hashable {
    package let id: String
    package let name: String
    package let address: String
    package let udpPort: Int?
    package let live: LinkState
    package let record: PairingRecord
    /// Median heartbeat round trip halved, nil until measured.
    package let latencyMs: Double?
    package let compat: ProtocolCompat
    package let kind: ConnectionKind
    /// The bound pads in the order of the indices they hold.
    package let boundSlotIds: [String]
    /// Dynamic capacity reported by the receiver (up to 16 on Satellite, 4 on Moonlight).
    package let maxControllers: Int
    /// Privacy-isolated count of slots held by other clients (`elsewhere`).
    package let otherSlots: Int

    package init(
        id: String,
        name: String,
        address: String = "",
        udpPort: Int? = nil,
        live: LinkState,
        record: PairingRecord = .paired,
        latencyMs: Double? = nil,
        compat: ProtocolCompat = .unknown,
        kind: ConnectionKind = .satellite,
        boundSlotIds: [String] = [],
        maxControllers: Int? = nil,
        otherSlots: Int = 0
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.udpPort = udpPort
        self.live = live
        self.record = record
        self.latencyMs = latencyMs
        self.compat = compat
        self.kind = kind
        self.boundSlotIds = boundSlotIds
        let defaultMax = kind == .moonlight ? SatelliteSlots.maxPerMoonlight : SatelliteSlots.maxPerSatellite
        self.maxControllers = maxControllers ?? defaultMax
        self.otherSlots = max(0, otherSlots)
    }

    package var hasRoomForAnotherSlot: Bool {
        boundSlotIds.count < maxControllers
    }

    /// What the row is known by: its name, or its address when it has none.
    package var recordName: String {
        name.isEmpty ? address : name
    }
}
