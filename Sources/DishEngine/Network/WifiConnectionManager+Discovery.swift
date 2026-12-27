// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

extension WifiConnectionManager {

    /// Opaque handle to cancel an active continuous discovery browser.
    package struct ContinuousDiscoveryHandle {
        package let cancel: @Sendable () -> Void

        package init(cancel: @escaping @Sendable () -> Void) {
            self.cancel = cancel
        }
    }

    /// The LAN as one call: the Bonjour browse for `_satellite._udp`, which
    /// also says whether iOS held it on the Local Network policy. dish-mac's
    /// legacy beacon needs the multicast entitlement here (Tests/PARITY.md).
    /// The app runs the live path; tests script a LAN.
    package struct DiscoveryPaths {
        let scan: @Sendable () async -> ScanResult
        let startContinuous: (@Sendable (@escaping @MainActor @Sendable ([DiscoveredServer], Bool) -> Void) -> ContinuousDiscoveryHandle)?

        package init(
            scan: @escaping @Sendable () async -> ScanResult,
            startContinuous: (@Sendable (@escaping @MainActor @Sendable ([DiscoveredServer], Bool) -> Void) -> ContinuousDiscoveryHandle)? =
                nil
        ) {
            self.scan = scan
            self.startContinuous = startContinuous
        }

        package static let live = DiscoveryPaths(
            scan: {
                let mdns = await MdnsBrowser.discover()
                return ScanResult(mdns: mdns.found, localNetworkDenied: mdns.localNetworkDenied)
            },
            startContinuous: { onUpdate in
                let browse = MdnsBrowser.startContinuous { update in
                    Task { @MainActor in
                        onUpdate(update.found, update.localNetworkDenied)
                    }
                }
                return ContinuousDiscoveryHandle(cancel: browse.cancel)
            }
        )
    }

    /// Who asked for a scan. Only the user's own scan says it heard nothing;
    /// the one a page runs as it opens lets its empty state speak instead.
    enum ScanTrigger {
        case user
        case pageOpened
    }

    /// One scan's results, and whether iOS refused this app the local
    /// network while it ran.
    package struct ScanResult {
        let mdns: [DiscoveredServer]
        let localNetworkDenied: Bool

        package init(mdns: [DiscoveredServer], localNetworkDenied: Bool = false) {
            self.mdns = mdns
            self.localNetworkDenied = localNetworkDenied
        }

        /// One row per stable id, by name.
        var merged: [DiscoveredServer] {
            mergeDiscovered(mdns)
        }

        /// What the scan tells the user: a refusal first, since nothing heard
        /// can be reached; else that nothing answered; nil when something was
        /// heard on an open network.
        var failure: ConnectionFailure? {
            if localNetworkDenied {
                return .localNetworkDenied
            }
            return merged.isEmpty ? .noServersFound : nil
        }
    }

    /// Starts continuous foreground Bonjour browsing for Satellites when supported by `discovery`.
    func startContinuousDiscovery() {
        guard !isContinuousDiscoveryActive, let start = discovery.startContinuous else { return }
        markContinuousActive()
        beginContinuousBrowse(using: start)
    }

    /// Cancels continuous foreground Bonjour browsing immediately.
    func stopContinuousDiscovery() {
        continuousGeneration += 1
        continuousHandle?.cancel()
        continuousHandle = nil
        clearContinuousStateIfActive()
    }

    /// Restarts continuous browsing without dropping `isContinuousDiscoveryActive`
    /// so explicit `Scan again` / `Rescan` forces fresh mDNS queries without flicker.
    func restartContinuousDiscoveryIfActive() {
        guard isContinuousDiscoveryActive, let start = discovery.startContinuous else { return }
        continuousGeneration += 1
        continuousHandle?.cancel()
        beginContinuousBrowse(using: start)
    }

    private func beginContinuousBrowse(
        using start: @Sendable (@escaping @MainActor @Sendable ([DiscoveredServer], Bool) -> Void) -> ContinuousDiscoveryHandle
    ) {
        let generation = continuousGeneration
        continuousHandle = start { [weak self] servers, denied in
            self?.adoptContinuousUpdate(servers, localNetworkDenied: denied, generation: generation)
        }
    }

    private func adoptContinuousUpdate(_ servers: [DiscoveredServer], localNetworkDenied denied: Bool, generation: Int) {
        guard generation == continuousGeneration, isContinuousDiscoveryActive else { return }
        let merged = mergeDiscovered(servers)
        applyDiscoveredDiff(merged, localNetworkDenied: denied)
        store.refreshFromDiscovery(merged)
        refreshRemembered()
        rehomeIdleConnections(to: merged)
        if denied {
            stopContinuousDiscovery()
            onLocalNetworkDenied?()
        }
    }

    /// Run the discovery path and adopt what it heard. One scan at a time;
    /// `finished` runs on the main actor once the scan is adopted.
    func startDiscovery(trigger: ScanTrigger = .user, finished: (@MainActor () -> Void)? = nil) {
        if isContinuousDiscoveryActive {
            restartContinuousDiscoveryIfActive()
        }
        guard markScanStarted() else { return }
        let paths = discovery
        Task { [weak self] in
            let scan = await paths.scan()
            self?.adoptScan(scan, trigger: trigger)
            finished?()
        }
    }

    /// Publish a finished scan, re-home remembered satellites whose address
    /// moved, and point idle pool entries at their current endpoint.
    private func adoptScan(_ scan: ScanResult, trigger: ScanTrigger) {
        let merged = scan.merged
        Self.discoveryLog.info("discovery scan: mdns=\(scan.mdns.count) denied=\(scan.localNetworkDenied)")
        publishScan(merged, localNetworkDenied: scan.localNetworkDenied)
        store.refreshFromDiscovery(merged)
        refreshRemembered()
        rehomeIdleConnections(to: merged)
        if scan.localNetworkDenied {
            stopContinuousDiscovery()
            onLocalNetworkDenied?()
        }
        if trigger == .user, let failure = scan.failure {
            emit(.scanFailed(failure))
        }
    }

    private func rehomeIdleConnections(to merged: [DiscoveredServer]) {
        for server in merged {
            guard let conn = connections[server.id], conn.state == .idle else { continue }
            conn.updateServer(server)
        }
    }

    /// Caches the freshest known server record under both its stable id and
    /// its legacy `wifi:<ip>:<udpPort>` alias so pairing lookups survive mDNS
    /// churn and `ip:port` -> `mid:` identity upgrades.
    func cacheServer(_ server: DiscoveredServer) {
        serverCache[server.id] = server
        serverCache["wifi:\(server.ip):\(server.udpPort)"] = server
    }

    func removeCachedServer(id: String, server: DiscoveredServer?) {
        serverCache.removeValue(forKey: id)
        if let server {
            serverCache.removeValue(forKey: server.id)
            serverCache.removeValue(forKey: "wifi:\(server.ip):\(server.udpPort)")
        }
    }

    /// The freshest record of a satellite: the pooled connection's, then the
    /// scan's, then the remembered one, then the last-seen cache.
    package func knownServer(_ id: String) -> DiscoveredServer? {
        let pooled = connections[id]?.server
        let discovered = discoveredServers.first { $0.id == id }
        let remembered = rememberedServers.first { $0.id == id }?.toDiscovered()
        return pooled ?? discovered ?? remembered ?? serverCache[id]
    }
}

struct SatelliteDiffKey: Equatable {
    let id: String
    let name: String
    let ip: String
    let udpPort: Int
    let pairPort: Int
    let httpPort: Int
    let machineId: String
}

func satelliteDiffKeys(_ servers: [DiscoveredServer]) -> [SatelliteDiffKey] {
    servers.map {
        SatelliteDiffKey(
            id: $0.id,
            name: $0.name,
            ip: $0.ip,
            udpPort: $0.udpPort,
            pairPort: $0.pairPort,
            httpPort: $0.httpPort,
            machineId: $0.machineId
        )
    }
}

/// One row per stable id, tagged as heard over Bonjour, sorted deterministically.
func mergeDiscovered(_ mdns: [DiscoveredServer]) -> [DiscoveredServer] {
    var byId: [String: DiscoveredServer] = [:]
    for var server in mdns {
        server.source = .mdns
        byId[server.id] = server
    }
    return byId.values.sorted { ($0.name, $0.ip, $0.udpPort, $0.id) < ($1.name, $1.ip, $1.udpPort, $1.id) }
}
