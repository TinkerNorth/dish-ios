// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The Moonlight host path, the sibling of WifiConnectionManager and the port
// of dish-android's MoonlightConnectionManager: discovery, PIN pairing, the
// probe that says how far a host is trusted, and the session lifecycle as
// the pure reducer's effects run against the HTTP, RTSP and ENet edges.
//
// ONE SESSION PER HOST, OWNED BY THE BINDINGS. `applyDesired` is the whole
// lifecycle: the first pad on a host launches (or resumes) and streams,
// later pads only announce themselves on the live stream, and the last pad
// leaving is what sends /cancel. Nothing else starts or stops a session.
// Everything that opens or closes one runs serialised, so two bindings
// arriving together cannot both decide they are the first pad on a host.

import DishCore
import Foundation
import Observation

/// What the manager tells the app, as data; the app words each case.
package enum MoonlightConnectionEvent: Equatable {
    /// The dish minted `pin`; the user types it into the host's own page.
    case pairingPinReady(host: MoonlightHost, pin: String)
    case paired(MoonlightHost)
    /// Pairing ran and did not end in trust; `reason` names which step gave up.
    case pairingFailed(host: MoonlightHost, reason: MoonlightPairingFailure)
    /// The host answered under another uniqueid, so the old pairing is dead.
    case hostReplaced(MoonlightHost)
    /// The host refused to start an app because one is already running; when
    /// `resumable` the dish could take it over, else somebody else's.
    case appAlreadyRunning(host: MoonlightHost, resumable: Bool)
    /// The host said it would hand its session back and then would not.
    case rejoinRefused(MoonlightHost)
    /// The host refused for a reason of its own; `message` is its own wording.
    case launchRefused(host: MoonlightHost, message: String)
    /// The app started and the stream did not come up, so it was cancelled again.
    case setupFailed(MoonlightHost)
    /// The host already carries the four controllers a session can hold.
    case hostFull(MoonlightHost)
    /// The host ended the session; nothing is recoverable without a new one.
    case endedByHost(MoonlightHost)
    /// The dish asked the host to close the app it runs; the host does not say whether it will.
    case appCloseRequested(MoonlightHost)
    case noHostAnswered(address: String)
    case noAppsAvailable(MoonlightHost)
    /// The picked app is no longer on the host's list, so nothing was launched.
    case appRemoved(host: MoonlightHost, appName: String)
}

/// Why a pairing did not end in trust: which phase gave up, how, and the
/// host's own words when it had any.
package struct MoonlightPairingFailure: Equatable {
    package enum Kind: Equatable {
        /// This device has no identity to pair with: the keychain refused to mint one.
        case noIdentity
        case noCertificate
        case noChallengeResponse
        case noPairingSecret
        /// The host's hash or signature did not verify: a wrong PIN, or not
        /// the host that presented the certificate.
        case hostNotAuthentic
        /// Phase 4 or 5 did not confirm the pairing.
        case notConfirmed
    }

    package var phase: Int
    package var kind: Kind
    package var httpStatus: Int
    package var hostSaid: String

    package init(phase: Int, kind: Kind, httpStatus: Int, hostSaid: String) {
        self.phase = phase
        self.kind = kind
        self.httpStatus = httpStatus
        self.hostSaid = hostSaid
    }
}

/// How far a host is trusted, as of the last time it was asked. There is no
/// liveness in this protocol: pairing is one-time trust, the host never says
/// it revoked one, and a mutual-TLS call it answers is the only proof.
enum MoonlightTrustState: Equatable {
    case checking
    case paired
    case notPaired
    case unreachable
    /// A pairing is stored and the host does not answer.
    case remembered
    /// A pairing is stored and the host answered unpaired.
    case trustLost
    /// Another machine answers under the address.
    case replaced
}

struct MoonlightProbe: Equatable {
    var trust: MoonlightTrustState = .checking
    var apps: [MoonlightApp] = []
    var appsFetched = false
    var appsFailed = false
    var currentGame = 0

    /// What a probe of a host forgotten while it was being asked has to say: nothing is held for it.
    static let forgotten = MoonlightProbe(trust: .notPaired)
}

/// One binding's claim on a host session: which slot, and what pad to announce for it.
struct MoonlightPadRequest: Equatable {
    var slotId: String
    var announced: MoonlightAnnouncedPad
}

typealias MoonlightPairingIdentity = MoonlightClientIdentity & MoonlightSignatureVerifier

/// The published state is written here and by the manager's own extensions, never from outside the engine.
@MainActor
@Observable
package final class MoonlightConnectionManager {
    var connections: [String: MoonlightConnection] = [:]
    package internal(set) var discoveredHosts: [MoonlightHost] = [] {
        didSet {
            discoveredHostIds = Set(discoveredHosts.map(\.id))
        }
    }

    package private(set) var isScanning = false
    /// True while continuous foreground Bonjour browsing is running.
    package private(set) var isContinuousDiscoveryActive = false
    /// Hosts that answered a mutual-TLS call in this process: the only proof
    /// a pairing stands, so a row can say Paired and not merely Remembered.
    package internal(set) var verifiedHostIds: Set<String> = []
    /// Hosts this device holds a session open for.
    package internal(set) var sessionHostIds: Set<String> = []
    package internal(set) var pairingInFlight: Set<String> = []
    package internal(set) var rememberedHosts: [RememberedMoonlightHost] = [] {
        didSet {
            rememberedHostsById = Dictionary(rememberedHosts.map { ($0.id, $0) }) { first, _ in first }
        }
    }

    @ObservationIgnored private var discoveredHostIds: Set<String> = []
    @ObservationIgnored private var rememberedHostsById: [String: RememberedMoonlightHost] = [:]
    /// The pad bindings kept across restarts, mirrored so a pick drawn from
    /// one re-renders.
    var rememberedBindings: [RememberedMoonlightBinding] = []
    /// What each host last said about itself, for the diagnostics.
    var hostFacts: [String: MoonlightServerInfo] = [:]
    /// The apps each host listed the last time a probe read them: what the
    /// app picker offers.
    package internal(set) var hostApps: [String: [MoonlightApp]] = [:]
    /// Active Moonlight video+audio stream host id (`nil` when no Moonlight video is playing).
    package internal(set) var activeVideoHostId: String?
    /// Active Moonlight video app id & name.
    package internal(set) var activeVideoAppId: String?
    package internal(set) var activeVideoAppName: String?
    /// True while a Fast Path 3 live Moonlight stream reconnect (`Switching…`) is in flight.
    package internal(set) var isSwitchingVideoStream = false
    /// Active lock-free Moonlight RTP video+audio receiver (nil when controller-only).
    @ObservationIgnored var activeMediaReceiver: MoonlightMediaReceiver?
    @ObservationIgnored var activeVideoConfig: MoonlightStreamConfig?
    @ObservationIgnored var cachedVideoFormatDescription: VideoFormatDescriptionBox?
    @ObservationIgnored var enableVideoAudioHardware = true
    /// Resolves effective Moonlight launch/RTSP parameters from D-103 3-tier settings + display probe.
    @ObservationIgnored package var resolveStreamConfig: (
        @MainActor (_ hostId: String, _ appId: String) -> (config: MoonlightStreamConfig, virtualDisplay: Bool, doubleRefresh: Bool)
    )?
    /// What the hosts had to say; the app's to word.
    @ObservationIgnored package var onEvent: (@MainActor (MoonlightConnectionEvent) -> Void)?
    /// Notifies `AppModel` when a Moonlight video stream opens or closes its picture surface.
    @ObservationIgnored package var onVideoSurfaceEvent: (@MainActor (_ opened: Bool, _ hostId: String) -> Void)?
    /// A host joined or left the pool, or the records moved: the pads'
    /// routes and the desire follow.
    @ObservationIgnored package var onPoolChanged: (@MainActor () -> Void)?

    @ObservationIgnored let store: MoonlightHostStore
    @ObservationIgnored let gateway: any MoonlightHostGateway
    /// Nil until the keychain has minted one; a pairing before that fails as noIdentity.
    @ObservationIgnored private(set) var identity: (any MoonlightPairingIdentity)?
    @ObservationIgnored let edges: any MoonlightSessionEdges
    @ObservationIgnored let discover: @Sendable () async -> [MoonlightHost]
    @ObservationIgnored let continuousDiscover: (@Sendable (@escaping @MainActor @Sendable ([MoonlightHost]) -> Void)
        -> WifiConnectionManager.ContinuousDiscoveryHandle)?
    @ObservationIgnored private var continuousHandle: WifiConnectionManager.ContinuousDiscoveryHandle?
    @ObservationIgnored private var continuousGeneration = 0
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored let random: (Int) -> Data
    @ObservationIgnored let nonce: () -> String
    @ObservationIgnored lazy var uniqueId: String = store.uniqueId()
    @ObservationIgnored var desired: [String: [MoonlightPadRequest]] = [:]
    /// Hosts the user explicitly disconnected in this run; silent foreground
    /// sweeps leave them alone until asked again or Dish restarts (D-91).
    @ObservationIgnored var userDisconnectedHosts: Set<String> = []
    /// Bumped by forget, per host: a probe or a pairing notes the one it
    /// started under and writes nothing once it has moved.
    @ObservationIgnored var epochs: [String: Int] = [:]
    @ObservationIgnored var pairingGenerations: [String: Int] = [:]
    @ObservationIgnored var attempts: [String: MoonlightSessionAttempt] = [:]
    @ObservationIgnored private var chain: Task<Void, Never>?

    init(
        store: MoonlightHostStore,
        gateway: any MoonlightHostGateway,
        identity: (any MoonlightPairingIdentity)?,
        edges: any MoonlightSessionEdges = LiveMoonlightSessionEdges(),
        discover: @escaping @Sendable () async -> [MoonlightHost] = { await MoonlightDiscovery.discover() },
        continuousDiscover: (@Sendable (@escaping @MainActor @Sendable ([MoonlightHost]) -> Void) -> WifiConnectionManager
            .ContinuousDiscoveryHandle)? = nil,
        random: @escaping (Int) -> Data = { count in Data((0 ..< count).map { _ in UInt8.random(in: .min ... .max) }) },
        nonce: @escaping () -> String = { UUID().uuidString }
    ) {
        self.store = store
        self.gateway = gateway
        self.identity = identity
        self.edges = edges
        self.discover = discover
        self.continuousDiscover = continuousDiscover
        self.random = random
        self.nonce = nonce
        rememberedHosts = store.hosts()
        rememberedHostsById = Dictionary(rememberedHosts.map { ($0.id, $0) }) { first, _ in first }
        rememberedBindings = store.bindings()
    }

    func get(_ id: String) -> MoonlightConnection? {
        connections[id]
    }

    /// O(1) lookup preserving Observation tracking on `rememberedHosts`.
    func rememberedHost(id: String) -> RememberedMoonlightHost? {
        guard !rememberedHosts.isEmpty else { return nil }
        return rememberedHostsById[id]
    }

    /// O(1) lookup preserving Observation tracking on `discoveredHosts`.
    func isDiscovered(_ id: String) -> Bool {
        guard !discoveredHosts.isEmpty else { return false }
        return discoveredHostIds.contains(id)
    }

    /// Where a host's session stands, for the row's actions; nil for a host with no session object yet.
    package func phase(of hostId: String) -> MoonlightSessionPhase? {
        connections[hostId]?.phase
    }

    /// The identity minted off the main actor at launch.
    func adoptIdentity(_ identity: any MoonlightPairingIdentity) {
        self.identity = identity
    }

    func emit(_ event: MoonlightConnectionEvent) {
        onEvent?(event)
    }

    /// Everything that opens or closes a session runs here, one piece after
    /// another, and a forget waits for a session coming up on its host so it
    /// takes it down with the rest.
    func serialized(_ work: @escaping @MainActor () async -> Void) {
        let previous = chain
        chain = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    /// Waits for everything queued so far: the tests' way to see a converge land.
    func awaitQuiet() async {
        await chain?.value
    }

    // MARK: - Discovery

    /// Starts continuous foreground Bonjour browsing for `_nvstream._tcp.` when configured.
    package func startContinuousDiscovery() {
        guard !isContinuousDiscoveryActive, let continuousDiscover else { return }
        isContinuousDiscoveryActive = true
        beginContinuousBrowse(using: continuousDiscover)
    }

    /// Stops continuous foreground Bonjour browsing immediately.
    package func stopContinuousDiscovery() {
        continuousGeneration += 1
        continuousHandle?.cancel()
        continuousHandle = nil
        if isContinuousDiscoveryActive {
            isContinuousDiscoveryActive = false
        }
    }

    /// Restarts continuous browsing without dropping `isContinuousDiscoveryActive`
    /// so explicit `Scan again` / `Rescan` forces fresh mDNS queries without flicker.
    package func restartContinuousDiscoveryIfActive() {
        guard isContinuousDiscoveryActive, let continuousDiscover else { return }
        continuousGeneration += 1
        continuousHandle?.cancel()
        beginContinuousBrowse(using: continuousDiscover)
    }

    private func beginContinuousBrowse(
        using start: @Sendable (@escaping @MainActor @Sendable ([MoonlightHost]) -> Void) -> WifiConnectionManager.ContinuousDiscoveryHandle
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

    /// Browse for hosts and MERGE the answer into what is already known: one
    /// mDNS miss must not erase every host that was only ever discovered,
    /// and a binding pointing at one with it.
    package func startDiscovery() {
        if isContinuousDiscoveryActive {
            restartContinuousDiscoveryIfActive()
        }
        guard !isScanning else { return }
        isScanning = true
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

    /// Cancels an in-flight manual/opening Moonlight discovery scan immediately.
    package func cancelScan() {
        scanGeneration += 1
        scanTask?.cancel()
        scanTask = nil
        if isScanning {
            isScanning = false
        }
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

    /// Probe a typed address on `host[:port]` and add the host when it answers;
    /// typing an address is durable interest, so it is remembered.
    func addManualHost(_ address: String) {
        Task { @MainActor [weak self] in _ = await self?.addManual(address) }
    }

    /// Async variant used by the unified `Custom connection` sheet to report
    /// immediate connection/pairing progress and errors.
    func addManualHostOutcome(_ address: String) async -> MoonlightHost? {
        await addManual(address)
    }

    /// Non-mutating `/serverinfo` probe for `< 800 ms` parallel auto-probe (`D-98`).
    func probeEndpoint(host: String, port: UInt16) async -> AutoProbeHit? {
        let endpoint = MoonlightEndpoint(address: host, httpPort: port)
        guard let info = await plainServerInfo(endpoint), !Task.isCancelled else { return nil }
        return AutoProbeHit(
            protocolKind: info.vendorKind == .punktfunk ? .punktfunk : .moonlight,
            softwareKind: info.vendorKind,
            address: host,
            port: info.externalPort ?? port,
            hostname: info.hostname.isEmpty ? host : info.hostname,
            macAddress: info.mac
        )
    }

    private func addManual(_ address: String) async -> MoonlightHost? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = parseHostAddress(trimmed)
        let targetHost: String
        let targetPort: UInt16
        switch parsed {
        case let .valid(resolved):
            targetHost = resolved.host
            targetPort = resolved.httpPort.map { UInt16(truncatingIfNeeded: $0) } ?? MoonlightProtocol.httpPort
        case .invalid:
            targetHost = trimmed
            targetPort = MoonlightProtocol.httpPort
        }
        let endpoint = MoonlightEndpoint(address: targetHost, httpPort: targetPort)
        let info = await plainServerInfo(endpoint)
        guard !Task.isCancelled else { return nil }
        guard let info else {
            emit(.noHostAnswered(address: trimmed))
            return nil
        }
        let host = MoonlightHost(
            name: info.hostname.isEmpty ? targetHost : info.hostname,
            address: targetHost,
            httpPort: info.externalPort ?? targetPort,
            httpsPort: info.httpsPort ?? MoonlightProtocol.httpsPort,
            uniqueId: info.uniqueId,
            manual: true
        )
        mergeDiscovered(host)
        rememberInterest(host)
        keepFirstUniqueId(host.id, info)
        return host
    }

    func mergeDiscovered(_ host: MoonlightHost) {
        publishDiscoveredDiff(discoveredHosts.filter { $0.id != host.id } + [host])
    }

    // MARK: - The pool

    /// The pool entry for a host, created on first use with its link events
    /// routed back here.
    func findOrCreate(_ host: MoonlightHost) -> MoonlightConnection {
        if let existing = connections[host.id] {
            return existing
        }
        let fresh = MoonlightConnection(id: host.id, host: host)
        fresh.setEffectsRunner { [weak self, weak fresh] effects in
            guard let self, let fresh else { return }
            Task { @MainActor in await self.run(effects, on: fresh) }
        }
        connections[host.id] = fresh
        onPoolChanged?()
        return fresh
    }

    func hostFor(_ hostId: String) -> MoonlightHost? {
        store.host(id: hostId)?.host ?? connections[hostId]?.host ?? discoveredHosts.first { $0.id == hostId }
    }

    func publishSessionHosts() {
        let next = Set(connections.values.filter { $0.padCount > 0 && $0.phase != .idle }.map(\.id))
        if next != sessionHostIds {
            sessionHostIds = next
            onPoolChanged?()
        }
    }

    func epochOf(_ hostId: String) -> Int {
        epochs[hostId] ?? 0
    }

    /// Whether the host was forgotten since its epoch read `epoch`: nothing
    /// read before that is written after it.
    func forgottenSince(_ hostId: String, _ epoch: Int) -> Bool {
        epochOf(hostId) != epoch
    }

    func markVerified(_ hostId: String) {
        verifiedHostIds.insert(hostId)
    }

    func noteFacts(_ hostId: String, _ info: MoonlightServerInfo) {
        hostFacts[hostId] = info
    }
}
