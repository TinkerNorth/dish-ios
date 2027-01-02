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
        var policyTimer: (any DispatchSourceTimer)?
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

    deinit {
        state.withLock { $0.policyTimer?.cancel() }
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
            BonjourScan.resolveServiceEndpoint(
                endpoint,
                register: { connection in
                    let replaced = state.withLock { current -> (accept: Bool, previous: NWConnection?) in
                        guard !current.cancelled, current.resolving[endpoint] == txt else { return (false, nil) }
                        return (true, current.connections.updateValue(connection, forKey: endpoint))
                    }
                    replaced.previous?.cancel()
                    return replaced.accept
                },
                completion: { [weak self] _, host in
                    self?.resolvedEndpoint(endpoint, name: name, host: host, txt: txt)
                }
            )
        }
    }

    func cancel() {
        let tornDown = state.withLock { current -> ([NWConnection], (any DispatchSourceTimer)?)? in
            guard !current.cancelled else { return nil }
            current.cancelled = true
            current.policyGeneration += 1
            let conns = Array(current.connections.values)
            let timer = current.policyTimer
            current.policyTimer = nil
            current.connections = [:]
            current.resolved = [:]
            current.resolving = [:]
            return (conns, timer)
        }
        guard let (connections, timer) = tornDown else { return }
        timer?.cancel()
        browser.cancel()
        connections.forEach { $0.cancel() }
    }

    private func handleBrowserReady() {
        let settled = state.withLock { current -> (BonjourScan.ContinuousUpdate<Found>?, (any DispatchSourceTimer)?) in
            guard !current.cancelled else { return (nil, nil) }
            current.browserReady = true
            current.policyWaiting = false
            let changed = current.denialConfirmed
            current.denialConfirmed = false
            current.policyGeneration += 1
            let timer = current.policyTimer
            current.policyTimer = nil
            let snapshot = changed ? snapshotFrom(current) : BonjourScan.ContinuousUpdate(
                found: snapshotFound(current),
                localNetworkDenied: false
            )
            return (snapshot, timer)
        }
        settled.1?.cancel()
        if let snapshot = settled.0 {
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
        let timer = makeOneShotTimer(
            deadline: .now() + .milliseconds(policyGraceMs),
            on: .global(qos: .userInitiated)
        ) { [weak self] in
            self?.confirmPolicyDenial(generation: generation)
        }
        let obsolete = state.withLock { current -> (any DispatchSourceTimer)? in
            guard !current.cancelled, current.policyGeneration == generation else { return timer }
            let previous = current.policyTimer
            current.policyTimer = timer
            return previous
        }
        obsolete?.cancel()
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
