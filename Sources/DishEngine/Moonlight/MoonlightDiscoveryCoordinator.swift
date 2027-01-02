// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Owns Moonlight Bonjour discovery (`_nvstream._tcp.`), continuous foreground
/// browsing, one-shot scans, and manual host list merging.
@MainActor
@Observable
final class MoonlightDiscoveryCoordinator {
    var discoveredHosts: [MoonlightHost] = [] {
        didSet {
            discoveredHostIds = Set(discoveredHosts.map(\.id))
        }
    }

    private(set) var isScanning = false
    private(set) var isContinuousDiscoveryActive = false

    @ObservationIgnored private var discoveredHostIds: Set<String> = []
    @ObservationIgnored private let discover: @Sendable () async -> [MoonlightHost]
    @ObservationIgnored private let continuousDiscover: (@Sendable (@escaping @MainActor @Sendable ([MoonlightHost]) -> Void)
        -> WifiConnectionManager.ContinuousDiscoveryHandle)?
    @ObservationIgnored private var continuousHandle: WifiConnectionManager.ContinuousDiscoveryHandle?
    @ObservationIgnored private var continuousGeneration = 0
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored var onSweepStarted: (@MainActor () -> Void)?

    init(
        discover: @escaping @Sendable () async -> [MoonlightHost],
        continuousDiscover: (@Sendable (@escaping @MainActor @Sendable ([MoonlightHost]) -> Void)
            -> WifiConnectionManager.ContinuousDiscoveryHandle)?
    ) {
        self.discover = discover
        self.continuousDiscover = continuousDiscover
    }

    func isDiscovered(_ id: String) -> Bool {
        guard !discoveredHosts.isEmpty else { return false }
        return discoveredHostIds.contains(id)
    }

    func startContinuousDiscovery() {
        guard !isContinuousDiscoveryActive, let continuousDiscover else { return }
        isContinuousDiscoveryActive = true
        onSweepStarted?()
        beginContinuousBrowse(using: continuousDiscover)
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
        guard isContinuousDiscoveryActive, let continuousDiscover else { return }
        continuousGeneration += 1
        continuousHandle?.cancel()
        beginContinuousBrowse(using: continuousDiscover)
    }

    func startDiscovery() {
        if isContinuousDiscoveryActive {
            restartContinuousDiscoveryIfActive()
        }
        guard !isScanning else { return }
        isScanning = true
        onSweepStarted?()
        scanGeneration += 1
        let generation = scanGeneration
        let discover = discover
        scanTask = Task { @MainActor [weak self] in
            let found = await discover()
            guard let self, scanGeneration == generation else { return }
            scanTask = nil
            finishScan(found)
        }
    }

    func cancelScan() {
        scanGeneration += 1
        scanTask?.cancel()
        scanTask = nil
        if isScanning {
            isScanning = false
        }
    }

    func mergeDiscovered(_ host: MoonlightHost) {
        publishDiscoveredDiff(discoveredHosts.filter { $0.id != host.id } + [host])
    }

    func removeDiscovered(matching ids: Set<String>) {
        discoveredHosts.removeAll { ids.contains($0.id) }
    }

    private func beginContinuousBrowse(
        using start: @Sendable (@escaping @MainActor @Sendable ([MoonlightHost]) -> Void)
            -> WifiConnectionManager.ContinuousDiscoveryHandle
    ) {
        let generation = continuousGeneration
        continuousHandle = start { [weak self] found in
            self?.adoptContinuousDiscovery(found, generation: generation)
        }
    }

    private func adoptContinuousDiscovery(_ found: [MoonlightHost], generation: Int) {
        guard generation == continuousGeneration, isContinuousDiscoveryActive else { return }
        let manualOnly = discoveredHosts.filter { old in
            old.manual && !found.contains { $0.id == old.id }
        }
        let refreshed = found.map { incoming -> MoonlightHost in
            var copy = incoming
            if let existing = discoveredHosts.first(where: { $0.id == incoming.id }), existing.manual {
                copy.manual = true
            }
            return copy
        }
        publishDiscoveredDiff(manualOnly + refreshed)
    }

    private func finishScan(_ found: [MoonlightHost]) {
        let merged = discoveredHosts.filter { old in !found.contains { $0.id == old.id } } + found
        publishDiscoveredDiff(merged)
        isScanning = false
    }

    private func publishDiscoveredDiff(_ hosts: [MoonlightHost]) {
        var byId: [String: MoonlightHost] = [:]
        for host in hosts {
            byId[host.id] = host
        }
        let sorted = byId.values.sorted { ($0.name, $0.address, $0.id) < ($1.name, $1.address, $1.id) }
        if moonlightDiffKeys(sorted) != moonlightDiffKeys(discoveredHosts) {
            discoveredHosts = sorted
        }
    }
}
