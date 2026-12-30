// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// One protocol endpoint answered during `< 800 ms` parallel LAN auto-probe (D-98).
package struct AutoProbeHit: Equatable, Sendable {
    package let protocolKind: HostProtocolKind
    package let softwareKind: HostSoftwareKind
    package let address: String
    package let port: UInt16
    package let hostname: String
    package let macAddress: String?

    package init(
        protocolKind: HostProtocolKind,
        softwareKind: HostSoftwareKind,
        address: String,
        port: UInt16,
        hostname: String,
        macAddress: String? = nil
    ) {
        self.protocolKind = protocolKind
        self.softwareKind = softwareKind
        self.address = address
        self.port = port
        self.hostname = hostname
        self.macAddress = normalizeMacAddress(macAddress)
    }
}

/// Result of `< 800 ms` parallel auto-probe across Satellite (`9443`),
/// GameStream/Apollo/Vibepollo/Sunshine/Wolf (`47989`), and Punktfunk (`47990`).
package struct HostAutoProbeResult: Equatable, Sendable {
    package let address: String
    package let hits: [AutoProbeHit]
    package let elapsedMs: Int

    package var preferred: AutoProbeHit? {
        hits.first
    }

    package init(address: String, hits: [AutoProbeHit], elapsedMs: Int) {
        self.address = address
        self.hits = hits
        self.elapsedMs = elapsedMs
    }
}

/// Injectable parallel LAN host prober (`D-98`). Probes Satellite, Moonlight/
/// Apollo/Vibepollo/Sunshine/Wolf, and Punktfunk concurrently within a strict
/// `800 ms` budget so manual entry needs ONLY a single `host[:port]` field.
package struct HostAutoProbe: Sendable {
    package static let defaultBudgetMs = 800

    package typealias SatelliteProbeFn = @Sendable (_ host: String, _ port: UInt16) async -> AutoProbeHit?
    package typealias MoonlightProbeFn = @Sendable (_ host: String, _ port: UInt16) async -> AutoProbeHit?
    package typealias PunktfunkProbeFn = @Sendable (_ host: String, _ port: UInt16) async -> AutoProbeHit?

    private let satelliteProbe: SatelliteProbeFn
    private let moonlightProbe: MoonlightProbeFn
    private let punktfunkProbe: PunktfunkProbeFn

    package init(
        satelliteProbe: @escaping SatelliteProbeFn,
        moonlightProbe: @escaping MoonlightProbeFn,
        punktfunkProbe: @escaping PunktfunkProbeFn = { _, _ in nil }
    ) {
        self.satelliteProbe = satelliteProbe
        self.moonlightProbe = moonlightProbe
        self.punktfunkProbe = punktfunkProbe
    }

    /// Probes all enabled protocols in parallel under `budgetMs` (default 800 ms)
    /// and returns hits sorted by canonical D-98 priority.
    package func probe(
        host: String,
        explicitPort: UInt16? = nil,
        forcedProtocol: HostProtocolKind? = nil,
        budgetMs: Int = defaultBudgetMs
    ) async -> HostAutoProbeResult {
        let startNs = DispatchTime.now().uptimeNanoseconds
        let satPort = explicitPort ?? UInt16(defaultSatelliteClientPort)
        let mlPort = explicitPort ?? MoonlightProtocol.httpPort
        let pfPort = explicitPort ?? MoonlightProtocol.defaultPunktfunkPort
        let satFn = satelliteProbe
        let mlFn = moonlightProbe
        let pfFn = punktfunkProbe
        let timeoutNs = UInt64(max(budgetMs, 50)) * 1_000_000

        let hits: [AutoProbeHit] = await withTaskGroup(of: AutoProbeHit?.self) { group in
            if forcedProtocol == nil || forcedProtocol == .satellite {
                group.addTask { await Self.raceTimeout(timeoutNs) { await satFn(host, satPort) } }
            }
            if forcedProtocol == nil || forcedProtocol == .moonlight {
                group.addTask { await Self.raceTimeout(timeoutNs) { await mlFn(host, mlPort) } }
            }
            if forcedProtocol == nil || forcedProtocol == .punktfunk {
                group.addTask { await Self.raceTimeout(timeoutNs) { await pfFn(host, pfPort) } }
            }
            var collected: [AutoProbeHit] = []
            for await maybeHit in group {
                if let hit = maybeHit {
                    collected.append(hit)
                }
            }
            return collected.sorted { $0.protocolKind.defaultPriority < $1.protocolKind.defaultPriority }
        }
        let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds &- startNs) / 1_000_000)
        return HostAutoProbeResult(address: host, hits: hits, elapsedMs: elapsedMs)
    }

    private static func raceTimeout(
        _ timeoutNs: UInt64,
        operation: @escaping @Sendable () async -> AutoProbeHit?
    ) async -> AutoProbeHit? {
        await withTaskGroup(of: AutoProbeHit?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNs)
                return nil
            }
            let first: AutoProbeHit? = if let next = await group.next() {
                next
            } else {
                nil
            }
            group.cancelAll()
            return first
        }
    }
}

@MainActor
extension NetworkStack {
    /// The probe over this stack: its HTTPS client asks for a satellite's
    /// capabilities, its Moonlight manager asks a host who it is.
    var hostAutoProbe: HostAutoProbe {
        let http = wifi.http
        let moonlight = moonlight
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
