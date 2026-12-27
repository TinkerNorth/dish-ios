// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// A Punktfunk host discovered over Bonjour (`_punktfunk._udp.`), including
/// optional `--gamestream` port advertisements for immediate D-98 interop.
package struct PunktfunkHost: Equatable, Identifiable, Sendable {
    package let id: String
    package let name: String
    package let address: String
    package let port: UInt16
    package let gameStreamHttpPort: UInt16?
    package let gameStreamHttpsPort: UInt16?
    package let macAddress: String?
    package let protocolVersion: String

    package init(
        id: String,
        name: String,
        address: String,
        port: UInt16 = MoonlightProtocol.defaultPunktfunkPort,
        gameStreamHttpPort: UInt16? = nil,
        gameStreamHttpsPort: UInt16? = nil,
        macAddress: String? = nil,
        protocolVersion: String = "punktfunk/2"
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.port = port
        self.gameStreamHttpPort = gameStreamHttpPort
        self.gameStreamHttpsPort = gameStreamHttpsPort
        self.macAddress = normalizeMacAddress(macAddress)
        self.protocolVersion = protocolVersion
    }

    /// Converts a Punktfunk `--gamestream` advertisement into a `MoonlightHost`
    /// so Dish streams immediately via its clean-room GameStream pipeline.
    package func asGameStreamHost() -> MoonlightHost? {
        guard let httpPort = gameStreamHttpPort else { return nil }
        return MoonlightHost(
            name: name,
            address: address,
            httpPort: httpPort,
            httpsPort: gameStreamHttpsPort ?? MoonlightProtocol.httpsPort,
            macAddress: macAddress,
            vendorKind: .punktfunk
        )
    }
}

/// Bonjour discovery for `_punktfunk._udp.` hosts (D-98).
package enum PunktfunkDiscovery {
    package static let serviceType = MoonlightProtocol.punktfunkBonjourType
    package static let txtKeys = ["name", "mac", "ver", "port", "gs", "http", "https"]

    package struct BrowseHandle: Sendable {
        package let cancel: @Sendable () -> Void
    }

    package static func discover(timeoutMs: Int = BonjourScan.defaultTimeoutMs) async -> [PunktfunkHost] {
        await BonjourScan.discover(serviceType: serviceType, txtKeys: txtKeys, timeoutMs: timeoutMs) { name, host, txt in
            let parsed = makeHost(name: name, host: host, txt: txt)
            return (parsed.id, parsed)
        }.found
    }

    package static func startContinuous(
        onUpdate: @escaping @Sendable ([PunktfunkHost]) -> Void
    ) -> BrowseHandle {
        let browse = BonjourScan.startContinuous(
            serviceType: serviceType,
            txtKeys: txtKeys,
            make: { name, host, txt in
                let parsed = makeHost(name: name, host: host, txt: txt)
                return (parsed.id, parsed)
            },
            onUpdate: { update in
                onUpdate(update.found)
            }
        )
        return BrowseHandle(cancel: browse.cancel)
    }

    package static func makeHost(name: String, host: String, txt: [String: String]) -> PunktfunkHost {
        let port = txt["port"].flatMap(UInt16.init) ?? MoonlightProtocol.defaultPunktfunkPort
        let gsEnabled = txt["gs"] == "1" || txt["gs"]?.lowercased() == "true" || txt["http"] != nil
        let gsHttp = txt["http"].flatMap(UInt16.init) ?? (gsEnabled ? MoonlightProtocol.httpPort : nil)
        let gsHttps = txt["https"].flatMap(UInt16.init) ?? (gsEnabled ? MoonlightProtocol.httpsPort : nil)
        let resolvedName = txt["name"].flatMap { $0.isEmpty ? nil : $0 } ?? (name.isEmpty ? host : name)
        return PunktfunkHost(
            id: "punktfunk:\(host):\(port)",
            name: resolvedName,
            address: host,
            port: port,
            gameStreamHttpPort: gsHttp,
            gameStreamHttpsPort: gsHttps,
            macAddress: txt["mac"],
            protocolVersion: txt["ver"] ?? "punktfunk/2"
        )
    }
}
