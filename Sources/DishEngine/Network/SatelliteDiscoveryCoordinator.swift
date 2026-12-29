// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation
import os

/// Owns Satellite Bonjour discovery (one-shot scans and D-83 continuous
/// foreground browsing), local-network denial tracking, and the last-seen
/// server snapshot cache.
@MainActor
@Observable
final class SatelliteDiscoveryCoordinator {
    nonisolated static let log = Logger(subsystem: "com.tinkernorth.dish.ios", category: "discovery")

    var discoveredServers: [DiscoveredServer] = [] {
        didSet {
            discoveredIdSet = Set(discoveredServers.map(\.id))
        }
    }

    private(set) var isScanning = false
    private(set) var isContinuousDiscoveryActive = false
    private(set) var localNetworkDenied: Bool?

    @ObservationIgnored private var discoveredIdSet: Set<String> = []
    @ObservationIgnored var serverCache: [String: DiscoveredServer] = [:]
    @ObservationIgnored private let discovery: WifiConnectionManager.DiscoveryPaths
    @ObservationIgnored private let store: ConnectionStore
    @ObservationIgnored private var continuousHandle: WifiConnectionManager.ContinuousDiscoveryHandle?
    @ObservationIgnored private var continuousGeneration = 0
    @ObservationIgnored var onLocalNetworkDenied: (@MainActor () -> Void)?
    @ObservationIgnored var onAdopted: (@MainActor ([DiscoveredServer]) -> Void)?
    @ObservationIgnored var onScanFailed: (@MainActor (ConnectionFailure) -> Void)?

    init(discovery: WifiConnectionManager.DiscoveryPaths, store: ConnectionStore) {
        self.discovery = discovery
        self.store = store
    }

    func isDiscovered(_ id: String) -> Bool {
        guard !discoveredServers.isEmpty else { return false }
        return discoveredIdSet.contains(id)
    }

    func startContinuousDiscovery() {
        guard !isContinuousDiscoveryActive, let start = discovery.startContinuous else { return }
        if !isContinuousDiscoveryActive {
            isContinuousDiscoveryActive = true
        }
        beginContinuousBrowse(using: start)
    }

    func stopContinuousDiscovery() {
        continuousGeneration += 1
        continuousHandle?.cancel()
        continuousHandle = nil
        if isContinuousDiscoveryActive {
            isContinuousDiscoveryActive = false
        }
    }

    func restartContinuousDiscoveryIfActive() {
        guard isContinuousDiscoveryActive, let start = discovery.startContinuous else { return }
        continuousGeneration += 1
        continuousHandle?.cancel()
        beginContinuousBrowse(using: start)
    }

    func startDiscovery(trigger: WifiConnectionManager.ScanTrigger = .user, finished: (@MainActor () -> Void)? = nil) {
        if isContinuousDiscoveryActive {
            restartContinuousDiscoveryIfActive()
        }
        guard !isScanning else { return }
        isScanning = true
        let paths = discovery
        Task { [weak self] in
            let scan = await paths.scan()
            self?.adoptScan(scan, trigger: trigger)
            finished?()
        }
    }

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

    func removeDiscovered(matching ids: Set<String>) {
        discoveredServers.removeAll { ids.contains($0.id) }
    }

    func cachedServer(for id: String) -> DiscoveredServer? {
        discoveredServers.first { $0.id == id } ?? serverCache[id]
    }

    private func beginContinuousBrowse(
        using start: @Sendable (@escaping @MainActor @Sendable ([DiscoveredServer], Bool) -> Void)
            -> WifiConnectionManager.ContinuousDiscoveryHandle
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
        onAdopted?(merged)
        if denied {
            stopContinuousDiscovery()
            onLocalNetworkDenied?()
        }
    }

    private func adoptScan(_ scan: WifiConnectionManager.ScanResult, trigger: WifiConnectionManager.ScanTrigger) {
        let merged = scan.merged
        Self.log.info("discovery scan: mdns=\(scan.mdns.count) denied=\(scan.localNetworkDenied)")
        applyDiscoveredDiff(merged, localNetworkDenied: scan.localNetworkDenied)
        isScanning = false
        store.refreshFromDiscovery(merged)
        onAdopted?(merged)
        if scan.localNetworkDenied {
            stopContinuousDiscovery()
            onLocalNetworkDenied?()
        }
        if trigger == .user, let failure = scan.failure {
            onScanFailed?(failure)
        }
    }

    private func applyDiscoveredDiff(_ servers: [DiscoveredServer], localNetworkDenied denied: Bool) {
        for server in servers {
            cacheServer(server)
        }
        if satelliteDiffKeys(servers) != satelliteDiffKeys(discoveredServers) {
            discoveredServers = servers
        }
        if localNetworkDenied != denied {
            localNetworkDenied = denied
        }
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

func mergeDiscovered(_ mdns: [DiscoveredServer]) -> [DiscoveredServer] {
    var byId: [String: DiscoveredServer] = [:]
    for var server in mdns {
        server.source = .mdns
        byId[server.id] = server
    }
    return byId.values.sorted { ($0.name, $0.ip, $0.udpPort, $0.id) < ($1.name, $1.ip, $1.udpPort, $1.id) }
}
