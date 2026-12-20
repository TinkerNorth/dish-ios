// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Network
import Synchronization

/// Event-driven continuous Bonjour collector (no polling): tracks live endpoints
/// by `NWEndpoint`, resolves additions/TXT updates to IPv4, removes departed
/// services, and tears down cleanly when cancelled.
final class ContinuousBonjourCollector<Found: Sendable>: Sendable {
    private struct ResolvedEntry {
        let txt: [String: String]
        let id: String
        let found: Found
    }

    private struct State {
        var cancelled = false
        var browserReady = false
        var policyWaiting = false
        var denialConfirmed = false
        var policyGeneration = 0
        var resolved: [NWEndpoint: ResolvedEntry] = [:]
        var resolving: [NWEndpoint: [String: String]] = [:]
        /// In-flight endpoint resolution connections, pruned as soon as they
        /// resolve, depart, or are replaced so cancelled connections never accumulate.
        var connections: [NWEndpoint: NWConnection] = [:]
    }

    private let state = Mutex(State())
    private let browser: NWBrowser
    private let txtKeys: [String]
    private let policyGraceMs: Int
    private let make: BonjourScan.Factory<Found>
    private let onUpdate: @Sendable (BonjourScan.ContinuousUpdate<Found>) -> Void

    init(
        browser: NWBrowser,
        txtKeys: [String],
        policyGraceMs: Int,
        make: @escaping BonjourScan.Factory<Found>,
        onUpdate: @escaping @Sendable (BonjourScan.ContinuousUpdate<Found>) -> Void
    ) {
        self.browser = browser
        self.txtKeys = txtKeys
        self.policyGraceMs = policyGraceMs
        self.make = make
        self.onUpdate = onUpdate
    }

    func browserState(_ browserState: NWBrowser.State) {
        switch browserState {
        case .ready:
            handleBrowserReady()
        case let .waiting(error):
            handleBrowserWaiting(error)
        case let .failed(error):
            handleBrowserFailed(error)
        case .setup, .cancelled:
            break
        @unknown default:
            break
        }
    }

    func handleResults(_ results: Set<NWBrowser.Result>) {
        let plan = state.withLock { current -> (
            cancelled: [NWConnection],
            pending: [(NWEndpoint, String, [String: String])],
            snapshot: BonjourScan.ContinuousUpdate<Found>?
        ) in
            guard !current.cancelled else { return ([], [], nil) }
            let endpoints = Set(results.map(\.endpoint))
            let removedResolved = !Set(current.resolved.keys).isSubset(of: endpoints)
            current.resolved = current.resolved.filter { endpoints.contains($0.key) }
            current.resolving = current.resolving.filter { endpoints.contains($0.key) }
            var departedConnections: [NWConnection] = []
            for (endpoint, conn) in current.connections where !endpoints.contains(endpoint) {
                departedConnections.append(conn)
                current.connections.removeValue(forKey: endpoint)
            }
            current.browserReady = true
            current.policyWaiting = false
            current.denialConfirmed = false
            current.policyGeneration += 1
            var pending: [(NWEndpoint, String, [String: String])] = []
            for result in results {
                guard case let .service(name, _, _, _) = result.endpoint else { continue }
                let txt = BonjourScan.txtEntries(result.metadata, txtKeys: txtKeys)
                if current.resolved[result.endpoint]?.txt == txt || current.resolving[result.endpoint] == txt {
                    continue
                }
                current.resolving[result.endpoint] = txt
                pending.append((result.endpoint, name, txt))
            }
            let snapshot = removedResolved ? snapshotFrom(current) : nil
            return (departedConnections, pending, snapshot)
        }
        plan.cancelled.forEach { $0.cancel() }
        if let snapshot = plan.snapshot {
            onUpdate(snapshot)
        }
        startResolving(plan.pending)
    }

    private func startResolving(_ pending: [(NWEndpoint, String, [String: String])]) {
        for (endpoint, name, txt) in pending {
            let connection = BonjourScan.resolveEndpoint(endpoint) { [weak self] host in
                self?.resolvedEndpoint(endpoint, name: name, host: host, txt: txt)
            }
            let toCancel = state.withLock { current -> NWConnection? in
                guard !current.cancelled, current.resolving[endpoint] == txt else { return connection }
                return current.connections.updateValue(connection, forKey: endpoint)
            }
            toCancel?.cancel()
        }
    }

    func cancel() {
        let connections = state.withLock { current -> [NWConnection]? in
            guard !current.cancelled else { return nil }
            current.cancelled = true
            current.policyGeneration += 1
            let conns = Array(current.connections.values)
            current.connections = [:]
            current.resolved = [:]
            current.resolving = [:]
            return conns
        }
        guard let connections else { return }
        browser.cancel()
        connections.forEach { $0.cancel() }
    }

    private func handleBrowserReady() {
        let snapshot = state.withLock { current -> BonjourScan.ContinuousUpdate<Found>? in
            guard !current.cancelled else { return nil }
            current.browserReady = true
            current.policyWaiting = false
            let changed = current.denialConfirmed
            current.denialConfirmed = false
            current.policyGeneration += 1
            return changed ? snapshotFrom(current) : BonjourScan.ContinuousUpdate(
                found: snapshotFound(current),
                localNetworkDenied: false
            )
        }
        if let snapshot {
            onUpdate(snapshot)
        }
    }

    private func handleBrowserWaiting(_ error: NWError) {
        guard LocalNetworkProbe.isLocalNetworkDenial(error) else { return }
        let generation = state.withLock { current -> Int? in
            guard !current.cancelled else { return nil }
            current.browserReady = false
            current.policyWaiting = true
            current.policyGeneration += 1
            return current.policyGeneration
        }
        guard let generation else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(policyGraceMs)) { [weak self] in
            self?.confirmPolicyDenial(generation: generation)
        }
    }

    private func handleBrowserFailed(_ error: NWError) {
        let isDenied = LocalNetworkProbe.isLocalNetworkDenial(error)
        let snapshot = state.withLock { current -> BonjourScan.ContinuousUpdate<Found>? in
            guard !current.cancelled else { return nil }
            current.browserReady = false
            current.policyWaiting = isDenied
            current.denialConfirmed = isDenied
            return isDenied ? snapshotFrom(current) : nil
        }
        if let snapshot {
            onUpdate(snapshot)
        }
        cancel()
    }

    private func confirmPolicyDenial(generation: Int) {
        let snapshot = state.withLock { current -> BonjourScan.ContinuousUpdate<Found>? in
            guard !current.cancelled, current.policyGeneration == generation, current.policyWaiting, !current.browserReady else {
                return nil
            }
            current.denialConfirmed = true
            return snapshotFrom(current)
        }
        if let snapshot {
            onUpdate(snapshot)
        }
    }

    private func resolvedEndpoint(_ endpoint: NWEndpoint, name: String, host: String?, txt: [String: String]) {
        let made = host.map { make(name, $0, txt) }
        let snapshot = state.withLock { current -> BonjourScan.ContinuousUpdate<Found>? in
            guard !current.cancelled, current.resolving[endpoint] == txt else { return nil }
            current.resolving.removeValue(forKey: endpoint)
            current.connections.removeValue(forKey: endpoint)
            guard let made else { return nil }
            current.resolved[endpoint] = ResolvedEntry(txt: txt, id: made.id, found: made.found)
            return snapshotFrom(current)
        }
        if let snapshot {
            onUpdate(snapshot)
        }
    }

    private func snapshotFound(_ current: State) -> [Found] {
        var byId: [String: Found] = [:]
        for entry in current.resolved.values {
            byId[entry.id] = entry.found
        }
        return Array(byId.values)
    }

    private func snapshotFrom(_ current: State) -> BonjourScan.ContinuousUpdate<Found> {
        BonjourScan.ContinuousUpdate(found: snapshotFound(current), localNetworkDenied: current.denialConfirmed)
    }
}
