// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import DishCore
import Foundation
import Observation

/// Thin `@MainActor` Moonlight pool facade composing `MoonlightDiscoveryCoordinator`,
/// `MoonlightHostProber`, `MoonlightPairingCoordinator`, `MoonlightBindingMemory`,
/// `MoonlightVideoStreamHost`, and `MoonlightSessionOrchestrator`.
@MainActor
@Observable
package final class MoonlightConnectionManager: MoonlightSessionOrchestratorHost {
    private(set) var connections: [String: MoonlightConnection] = [:]
    package private(set) var sessionHostIds: Set<String> = []

    @ObservationIgnored let store: MoonlightHostStore
    @ObservationIgnored let discoveryCoordinator: MoonlightDiscoveryCoordinator
    @ObservationIgnored let prober: MoonlightHostProber
    @ObservationIgnored let pairingCoordinator: MoonlightPairingCoordinator
    @ObservationIgnored let memory: MoonlightBindingMemory
    @ObservationIgnored let videoHost: MoonlightVideoStreamHost
    @ObservationIgnored let orchestrator: MoonlightSessionOrchestrator
    @ObservationIgnored private var runtime = RuntimeState()

    private struct RuntimeState {
        var uniqueId = ""
        var epochs: [String: Int] = [:]
        var onEvent: (@MainActor (MoonlightConnectionEvent) -> Void)?
        var onPoolChanged: (@MainActor () -> Void)?
    }

    init(
        store: MoonlightHostStore,
        gateway: any MoonlightHostGateway,
        identity: (any MoonlightPairingIdentity)?,
        edges: any MoonlightSessionEdges,
        discover: @escaping @Sendable () async -> [MoonlightHost],
        continuousDiscover: (@Sendable (@escaping @MainActor @Sendable ([MoonlightHost]) -> Void)
            -> WifiConnectionManager.ContinuousDiscoveryHandle)? = nil,
        random: @escaping (Int) -> Data = { count in Data((0 ..< count).map { _ in UInt8.random(in: .min ... .max) }) },
        nonce: @escaping () -> String = { UUID().uuidString }
    ) {
        self.store = store
        let uid = store.uniqueId()
        runtime = RuntimeState(uniqueId: uid)
        let uidProvider: @MainActor () -> String = { uid }
        let disc = MoonlightDiscoveryCoordinator(discover: discover, continuousDiscover: continuousDiscover)
        let hostProber = MoonlightHostProber(gateway: gateway, store: store, uniqueId: uidProvider, nonce: nonce)
        let bindingMemory = MoonlightBindingMemory(store: store)
        let video = MoonlightVideoStreamHost()
        let pair = MoonlightPairingCoordinator(
            gateway: gateway,
            store: store,
            prober: hostProber,
            memory: bindingMemory,
            identity: identity,
            uniqueId: uidProvider,
            random: random,
            nonce: nonce
        )
        let orch = MoonlightSessionOrchestrator(
            store: store,
            prober: hostProber,
            memory: bindingMemory,
            videoHost: video,
            edges: edges,
            uniqueId: uidProvider,
            random: random,
            nonce: nonce
        )
        discoveryCoordinator = disc
        prober = hostProber
        memory = bindingMemory
        videoHost = video
        pairingCoordinator = pair
        orchestrator = orch
        orch.host = self
        bindingMemory.onPoolChanged = { [weak self] in self?.notifyPoolChanged() }
        disc.onSweepStarted = { [weak self] in self?.reprobeUnpairedManualHosts() }
    }

    /// Re-probes remembered unpaired Moonlight hosts so a manually added host
    /// that went offline leaves `discoveredHosts` on a fresh scan (`D4`), and
    /// reappears when it answers again.
    private func reprobeUnpairedManualHosts() {
        for record in store.hosts() where !record.paired && !record.refused {
            let epoch = epochOf(record.id)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let answered = await prober.plainServerInfo(record.host.endpoint) != nil
                guard !forgottenSince(record.id, epoch),
                      let latest = store.host(id: record.id),
                      !latest.paired,
                      !latest.refused else { return }
                let listed = discoveryCoordinator.discoveredHosts.first { $0.id == record.id }
                if answered, listed == nil {
                    var host = latest.host
                    host.manual = true
                    discoveryCoordinator.mergeDiscovered(host)
                } else if !answered, listed?.manual == true {
                    discoveryCoordinator.removeDiscovered(matching: [record.id])
                }
            }
        }
    }

    var allConnectionIds: [String] {
        Array(connections.keys)
    }

    func get(_ id: String) -> MoonlightConnection? {
        connections[id]
    }

    func connection(for hostId: String) -> MoonlightConnection? {
        connections[hostId]
    }

    package func phase(of hostId: String) -> MoonlightSessionPhase? {
        connections[hostId]?.phase
    }

    func findOrCreate(_ host: MoonlightHost) -> MoonlightConnection {
        if let existing = connections[host.id] {
            return existing
        }
        let fresh = MoonlightConnection(id: host.id, host: host)
        fresh.setEffectsRunner { [weak self, weak fresh] effects in
            guard let self, let fresh else { return }
            Task { @MainActor in await self.orchestrator.run(effects, on: fresh) }
        }
        connections[host.id] = fresh
        notifyPoolChanged()
        return fresh
    }

    func removeConnection(for id: String) -> MoonlightConnection? {
        connections.removeValue(forKey: id)
    }

    func hostFor(_ hostId: String) -> MoonlightHost? {
        store.host(id: hostId)?.host
            ?? connections[hostId]?.host
            ?? discoveryCoordinator.discoveredHosts.first { $0.id == hostId }
    }

    func publishSessionHosts(notifyEvenIfUnchanged: Bool = false) {
        let next = Set(connections.values.filter { $0.padCount > 0 && $0.phase != .idle }.map(\.id))
        let changed = next != sessionHostIds
        if changed {
            sessionHostIds = next
        }
        if changed || notifyEvenIfUnchanged {
            notifyPoolChanged()
        }
    }

    func emit(_ event: MoonlightConnectionEvent) {
        runtime.onEvent?(event)
    }

    func notifyPoolChanged() {
        runtime.onPoolChanged?()
    }

    func bumpEpoch(for hostId: String) {
        runtime.epochs[hostId, default: 0] += 1
    }

    func epochOf(_ hostId: String) -> Int {
        runtime.epochs[hostId] ?? 0
    }

    func forgottenSince(_ hostId: String, _ epoch: Int) -> Bool {
        epochOf(hostId) != epoch
    }

    func probeHost(_ host: MoonlightHost) async -> MoonlightProbe {
        await probe(host)
    }

    private func readRuntime<T>(_ read: (RuntimeState) -> T) -> T {
        read(runtime)
    }

    private func mutateRuntime(_ edit: (inout RuntimeState) -> Void) {
        edit(&runtime)
    }
}

package extension MoonlightConnectionManager {
    var discoveredHosts: [MoonlightHost] {
        get { discoveryCoordinator.discoveredHosts }
        set { discoveryCoordinator.discoveredHosts = newValue }
    }

    var isScanning: Bool {
        discoveryCoordinator.isScanning
    }

    var isContinuousDiscoveryActive: Bool {
        discoveryCoordinator.isContinuousDiscoveryActive
    }

    var verifiedHostIds: Set<String> {
        prober.verifiedHostIds
    }

    var probeAnsweredHostIds: Set<String> {
        prober.probeAnsweredHostIds
    }

    func probeWakeReachability(_ hostId: String) async -> Bool {
        guard let host = rememberedHost(id: hostId)?.host ?? connections[hostId]?.host else { return false }
        return await prober.probeWakeReachability(host)
    }

    var pairingInFlight: Set<String> {
        pairingCoordinator.pairingInFlight
    }

    var rememberedHosts: [RememberedMoonlightHost] {
        memory.rememberedHosts
    }

    var hostApps: [String: [MoonlightApp]] {
        prober.hostApps
    }

    var activeVideoHostId: String? {
        get { videoHost.activeVideoHostId }
        set { videoHost.activeVideoHostId = newValue }
    }

    var activeVideoAppId: String? {
        get { videoHost.activeVideoAppId }
        set { videoHost.activeVideoAppId = newValue }
    }

    var activeVideoAppName: String? {
        get { videoHost.activeVideoAppName }
        set { videoHost.activeVideoAppName = newValue }
    }

    var isSwitchingVideoStream: Bool {
        videoHost.isSwitchingVideoStream
    }

    var resolveStreamConfig: (
        @MainActor (_ hostId: String, _ appId: String) -> (config: MoonlightStreamConfig, virtualDisplay: Bool, doubleRefresh: Bool)
    )? {
        get { videoHost.resolveStreamConfig }
        set { videoHost.resolveStreamConfig = newValue }
    }

    var onEvent: (@MainActor (MoonlightConnectionEvent) -> Void)? {
        get { readRuntime(\.onEvent) }
        set { mutateRuntime { $0.onEvent = newValue } }
    }

    var onVideoSurfaceEvent: (@MainActor (_ opened: Bool, _ hostId: String) -> Void)? {
        get { videoHost.onVideoSurfaceEvent }
        set { videoHost.onVideoSurfaceEvent = newValue }
    }

    var onPoolChanged: (@MainActor () -> Void)? {
        get { readRuntime(\.onPoolChanged) }
        set { mutateRuntime { $0.onPoolChanged = newValue } }
    }
}

extension MoonlightConnectionManager {
    var rememberedBindings: [RememberedMoonlightBinding] {
        memory.rememberedBindings
    }

    var hostFacts: [String: MoonlightServerInfo] {
        prober.hostFacts
    }

    var activeMediaReceiver: MoonlightMediaReceiver? {
        videoHost.activeMediaReceiver
    }

    var activeVideoConfig: MoonlightStreamConfig? {
        videoHost.activeVideoConfig
    }

    var enableVideoAudioHardware: Bool {
        get { videoHost.enableVideoAudioHardware }
        set { videoHost.enableVideoAudioHardware = newValue }
    }

    var gateway: any MoonlightHostGateway {
        prober.gateway
    }

    var identity: (any MoonlightPairingIdentity)? {
        pairingCoordinator.identity
    }

    var desired: [String: [MoonlightPadRequest]] {
        orchestrator.desired
    }

    var userDisconnectedHosts: Set<String> {
        orchestrator.userDisconnectedHosts
    }

    var attempts: [String: MoonlightSessionAttempt] {
        orchestrator.attempts
    }

    var pairingGenerations: [String: Int] {
        pairingCoordinator.pairingGenerations
    }

    func markVerified(_ hostId: String) {
        prober.markVerified(hostId)
    }
}
