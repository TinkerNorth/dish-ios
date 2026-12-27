// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation
import Observation
import os
import Synchronization

/// What the manager tells the app: a satellite that wants a PIN, or a failure
/// the user may need to hear about.
/// Whose attempt failed: one the person made, which its rows word, or a
/// silent one of the pool's, which they word only when it says something
/// the person must act on.
package enum AttemptKind: Equatable {
    case own
    case silent
}

package enum ConnectionEvent: Equatable {
    case pairingRequired(DiscoveredServer)
    /// An attempt on the satellite failed; the rows word it by whose it was.
    case failure(serverId: String, ConnectionFailure, attempt: AttemptKind)
    /// A scan the person asked for failed.
    case scanFailed(ConnectionFailure)
    /// A pairing attempt's failure, which the pairing card for that satellite
    /// shows itself.
    case pairingFailed(serverId: String, failure: ConnectionFailure)
}

/// Hosts whose presented TLS certificate mismatched the stored TOFU pin. The
/// pin verifier records on URLSession's delegate queue; the manager consumes
/// on the main actor, so a mismatch surfaces as an identity problem rather
/// than as "unreachable".
final class PinMismatchLog: Sendable {
    private let hosts = Mutex<Set<String>>([])

    func record(_ host: String) {
        hosts.withLock { hosts in hosts.formUnion([host]) }
    }

    /// True, and the breadcrumb cleared, when `host` mismatched since the
    /// last consume.
    func consume(_ host: String) -> Bool {
        hosts.withLock { $0.remove(host) != nil }
    }
}

/// Whose attempt an intent is: the person's own, or the pool's.
func attemptKind(_ intent: ConnectIntent) -> AttemptKind {
    switch intent {
    case .userInitiated: .own
    case .autoReconnect, .retryAfterDeath: .silent
    }
}

/// Who asked for a connect. The person's own attempt is worded as a rule;
/// the automatic ones report through the row's state, and their failure
/// only when it says what the person must do.
enum ConnectIntent {
    case userInitiated
    case autoReconnect
    case retryAfterDeath
}

/// Owns the pool of live and remembered satellite sessions. Each session runs
/// its own socket, heartbeat and alive tick, so several satellites stream in
/// parallel. The pairing, approval, session, slots, discovery and lifecycle
/// flows live in the extensions of those names.
@MainActor
@Observable
package final class WifiConnectionManager {

    package internal(set) var connections: [String: WifiConnection] = [:]
    package internal(set) var discoveredServers: [DiscoveredServer] = [] {
        didSet {
            discoveredIdSet = Set(discoveredServers.map(\.id))
        }
    }

    package private(set) var isScanning = false
    /// True while continuous foreground Bonjour browsing is running.
    package private(set) var isContinuousDiscoveryActive = false
    /// Whether iOS held the last scan on the Local Network policy; nil
    /// before any scan finished.
    package private(set) var localNetworkDenied: Bool?
    /// Ids in the pair-and-handshake flow; the rows show a spinner.
    package private(set) var pairingInFlight: Set<String> = []
    /// Satellites that revoked this device's key, or never had one, and so
    /// read "Needs pairing" until a user-initiated pair succeeds.
    package internal(set) var staleSatelliteIds: Set<String> = []
    /// The store's rows, mirrored so a change re-derives the rows.
    package private(set) var rememberedServers: [RememberedWifi] = [] {
        didSet {
            rememberedById = Dictionary(rememberedServers.map { ($0.id, $0) }) { first, _ in first }
        }
    }

    @ObservationIgnored private var discoveredIdSet: Set<String> = []
    @ObservationIgnored private var rememberedById: [String: RememberedWifi] = [:]
    /// Last-seen discovered/pooled server snapshots keyed by both stable `id` and
    /// `wifi:<ip>:<udpPort>` so mDNS re-resolution or transient churn never drops
    /// `knownServer(_:)` mid-pairing (preventing the blank `.ended` sheet race).
    @ObservationIgnored var serverCache: [String: DiscoveredServer] = [:]
    /// Each satellite's pairing as the card shows it.
    package let pairingAttempts = PairingAttempts()
    /// Each bound pad's motion word from its satellite's last apply.
    package let motionStatus = MotionBackendStatusStore()
    /// Remembered per-PC screen grants and app lists across restarts (D-91).
    package let screenGrants: ScreenGrantStore

    /// A satellite that wants a PIN, or a failure; the app's to show.
    @ObservationIgnored var onEvent: (@MainActor (ConnectionEvent) -> Void)?
    /// The slot the satellite refused to plug, so the hub rolls it back.
    @ObservationIgnored var onSlotRegistrationFailed: (@MainActor (String) -> Void)?
    /// The satellite confirmed a slot plugged: connection id, slot id.
    @ObservationIgnored var onSlotApplied: (@MainActor (String, String) -> Void)?
    /// A connection's live client came or went: the pads' routes follow.
    @ObservationIgnored var onClientChanged: (@MainActor () -> Void)?
    /// A connection joined or left the pool: the return paths follow.
    @ObservationIgnored var onPoolChanged: (@MainActor () -> Void)?
    /// Protocol 6 `hostFeatures.screen` grant changed on a live session.
    @ObservationIgnored var onScreenGrantChanged: (@MainActor (String, Bool, String?) -> Void)?
    /// Protocol 6 `MSG_SCREEN_STATE` (0x0018) arrived for a live session.
    @ObservationIgnored var onScreenEpochNoticed: (@MainActor (String, UInt32) -> Void)?
    /// A live session dropped unexpectedly (`handleDead`, `handleClose`, or terminal auth).
    @ObservationIgnored var onConnectionDropped: (@MainActor (String) -> Void)?
    /// Continuous discovery observed OS Local Network policy denial.
    @ObservationIgnored var onLocalNetworkDenied: (@MainActor () -> Void)?
    /// Ordered background `POST /api/screen` stop tasks awaited before `DELETE /api/connections/{id}`.
    @ObservationIgnored var pendingBackgroundStops: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var continuousHandle: ContinuousDiscoveryHandle?
    @ObservationIgnored var continuousGeneration = 0

    nonisolated static let discoveryLog = Logger(subsystem: "com.tinkernorth.dish.ios", category: "discovery")

    @ObservationIgnored let store: ConnectionStore
    /// Path-B approval poll cadence; tests shrink it.
    @ObservationIgnored let approvalPolling: ApprovalPolling
    /// The LAN's discovery as one call; tests script a LAN.
    @ObservationIgnored let discovery: DiscoveryPaths
    /// The name the satellite shows for this iPhone, read at each request.
    @ObservationIgnored let deviceName: @MainActor () -> String
    @ObservationIgnored let now: @MainActor () -> Date
    @ObservationIgnored let tickIntervalNs: UInt64
    @ObservationIgnored lazy var deviceId = store.getOrCreateDeviceId()
    @ObservationIgnored let pinMismatches = PinMismatchLog()
    @ObservationIgnored lazy var pairing = PairingClient(pinVerifier: makePinVerifier())
    @ObservationIgnored lazy var http = HTTPClient(pinVerifier: makePinVerifier())
    /// In-flight connection setup tasks keyed by connection id so disconnect or
    /// custom-sheet dismissal cancels an outstanding probe cleanly.
    @ObservationIgnored var connectTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var connectGenerations: [String: Int] = [:]
    /// In-flight path-B approval polls by connection id, so a re-issued
    /// request supersedes the prior poll and forget or disconnect cancels it.
    @ObservationIgnored var approvalPolls: [String: Task<Void, Never>] = [:]
    /// In-flight path-A PIN submissions by connection id, so an approval
    /// landing first can stop the one it beat.
    @ObservationIgnored var pinSubmissions: [String: Task<Void, Never>] = [:]
    /// Per-connection reconnect throttle on the backoff curve.
    @ObservationIgnored var retry: [String: RetryState] = [:]
    @ObservationIgnored var retryTasks: [String: Task<Void, Never>] = [:]
    /// Per-satellite client catalog, read before the first session PUT.
    @ObservationIgnored var catalogs: [String: CatalogDTO] = [:]
    /// Per-satellite capabilities probe, read before the first session PUT.
    @ObservationIgnored var capabilities: [String: ServerCapabilitiesDTO] = [:]
    /// How long the support file waits for a satellite's own snapshot.
    @ObservationIgnored var snapshotTimeoutSeconds = HostSnapshotPolicy.timeoutSeconds
    /// Depth-counted so a superseded approval flow unwinding after its
    /// cancellation cannot clear the marker its successor holds.
    @ObservationIgnored private var pairingDepth: [String: Int] = [:]

    package init(
        store: ConnectionStore,
        deviceName: @escaping @MainActor () -> String,
        approvalPolling: ApprovalPolling = .standard,
        discovery: DiscoveryPaths = .live,
        now: @escaping @MainActor () -> Date = Date.init,
        tickIntervalNs: UInt64 = 1_000_000_000
    ) {
        self.store = store
        self.deviceName = deviceName
        self.approvalPolling = approvalPolling
        self.discovery = discovery
        self.now = now
        self.tickIntervalNs = tickIntervalNs
        screenGrants = store.makeScreenGrantStore()
        rememberedServers = store.remembered()
        rememberedById = Dictionary(rememberedServers.map { ($0.id, $0) }) { first, _ in first }
        store.warmKeyCache(ids: rememberedServers.map(\.id))
    }

    func emit(_ event: ConnectionEvent) {
        onEvent?(event)
    }

    func refreshRemembered() {
        let rows = store.remembered()
        if rows != rememberedServers {
            rememberedServers = rows
        }
    }

    // MARK: - Pairing-in-flight marker

    func beginPairing(_ id: String) {
        pairingDepth[id, default: 0] += 1
        pairingInFlight.insert(id)
    }

    func endPairing(_ id: String) {
        let depth = (pairingDepth[id] ?? 1) - 1
        if depth > 0 {
            pairingDepth[id] = depth
        } else {
            pairingDepth.removeValue(forKey: id)
            pairingInFlight.remove(id)
        }
    }

    // MARK: - Trust

    /// First contact pins the certificate's SHA-256 fingerprint for the host;
    /// a later certificate that differs is refused and breadcrumbed. Runs on
    /// URLSession's delegate queue, over the store's locked pins.
    func makePinVerifier() -> PinVerifier {
        let pins = store.pins
        let mismatches = pinMismatches
        return { host, der in
            let presented = sha256FingerprintHex(der)
            switch tofuVerdict(pinned: pins.pin(host: host), presented: presented) {
            case .trustFirstUse:
                pins.setPin(host: host, fingerprintHex: presented)
                return true
            case .match:
                return true
            case .mismatch:
                mismatches.record(host)
                return false
            }
        }
    }

    func get(_ id: String) -> WifiConnection? {
        connections[id]
    }

    /// O(1) lookup preserving Observation tracking on `rememberedServers`.
    func rememberedServer(id: String) -> RememberedWifi? {
        guard !rememberedServers.isEmpty else { return nil }
        return rememberedById[id]
    }

    /// O(1) lookup preserving Observation tracking on `discoveredServers`.
    func isDiscovered(_ id: String) -> Bool {
        guard !discoveredServers.isEmpty else { return false }
        return discoveredIdSet.contains(id)
    }

    // MARK: - Pool

    /// Insert `conn` into the pool and wire its signals: slot changes
    /// converge over REST, a send counter near exhaustion re-keys the
    /// session, and a client that comes or goes moves the pads' routes.
    func register(_ conn: WifiConnection) {
        cacheServer(conn.server)
        connections[conn.id] = conn
        conn.onTopologyChanged = { [weak self, weak conn] in
            guard let self, let conn else { return }
            Task { await self.syncSlots(conn) }
        }
        conn.onRekeyNeeded = { [weak self, weak conn] in
            guard let self, let conn else { return }
            Task { await self.rekeySession(conn) }
        }
        conn.onClientChanged = { [weak self] in self?.clientChanged() }
        conn.onScreenStateNotice = { [weak self, id = conn.id] epoch in
            self?.onScreenEpochNoticed?(id, epoch)
        }
        onPoolChanged?()
    }

    private func clientChanged() {
        onClientChanged?()
    }

    /// The pool entry for `server`, created and registered on first use.
    func pooledConnection(for server: DiscoveredServer) -> WifiConnection {
        cacheServer(server)
        let id = WifiConnection.idFor(server)
        if let existing = connections[id] {
            return existing
        }
        let fresh = WifiConnection(id: id, server: server, tickIntervalNs: tickIntervalNs)
        register(fresh)
        return fresh
    }

    /// The pool entry for a satellite known by id, made from its freshest
    /// record on first use: the pool's, then the scan's, then the store's.
    func pooledConnection(id: String) -> WifiConnection? {
        if let pooled = connections[id] {
            return pooled
        }
        return knownServer(id).map(pooledConnection(for:))
    }

    // MARK: - Scan state (written here; the discovery flow lives in its extension)

    /// True when a scan may start; a second request while one runs is dropped.
    func markScanStarted() -> Bool {
        if isScanning {
            return false
        }
        isScanning = true
        return true
    }

    func publishScan(_ servers: [DiscoveredServer], localNetworkDenied denied: Bool) {
        for server in servers {
            cacheServer(server)
        }
        if satelliteDiffKeys(servers) != satelliteDiffKeys(discoveredServers) {
            discoveredServers = servers
        }
        if localNetworkDenied != denied {
            localNetworkDenied = denied
        }
        isScanning = false
    }

    func applyDiscoveredDiff(_ servers: [DiscoveredServer], localNetworkDenied denied: Bool) {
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

    func clearContinuousStateIfActive() {
        if isContinuousDiscoveryActive {
            isContinuousDiscoveryActive = false
        }
    }

    func markContinuousActive() {
        if !isContinuousDiscoveryActive {
            isContinuousDiscoveryActive = true
        }
    }

    // MARK: - Stale markers

    func markStale(_ id: String) {
        if !staleSatelliteIds.contains(id) {
            staleSatelliteIds.insert(id)
        }
    }

    func clearStale(_ id: String) {
        if staleSatelliteIds.contains(id) {
            staleSatelliteIds.remove(id)
        }
    }

    // MARK: - Connect / disconnect / forget

    /// Idempotent: a second call while live or linking only refreshes the
    /// server record. A user action resets the backoff curve and lifts the
    /// replaced-session suppression.
    func connect(to server: DiscoveredServer, intent: ConnectIntent = .userInitiated) {
        let id = WifiConnection.idFor(server)
        if intent == .userInitiated {
            clearRetry(id)
        }
        if let existing = connections[id], existing.hasSession {
            existing.updateServer(server)
            return
        }
        let conn = pooledConnection(for: server)
        conn.updateServer(server)
        conn.markConnecting()
        startConnectTask(for: conn, server: server, intent: intent)
    }

    /// Every attempt's failure is told, marked by whose it was: the model
    /// words the person's own, and a silent one when it says what they must do.
    func emitFailure(_ id: String, _ intent: ConnectIntent, _ failure: ConnectionFailure) {
        emit(.failure(serverId: id, failure, attempt: attemptKind(intent)))
    }

    /// Graceful close: `DELETE /api/connections/{id}`. The row and the key
    /// survive. When `suppressAutoReconnect` is true (an explicit user
    /// Disconnect), the PC is parked out of silent reconnects and foreground
    /// sweeps until the person asks for it again or Dish restarts (D-91).
    @discardableResult
    func disconnect(id: String, suppressAutoReconnect: Bool = false) -> Task<Void, Never>? {
        cancelConnectTask(id)
        dropPairing(id)
        if suppressAutoReconnect {
            suppressRetry(id)
        } else {
            clearRetry(id)
        }
        let pendingScreenStop = pendingBackgroundStops.removeValue(forKey: id)
        guard let conn = connections[id] else { return pendingScreenStop }
        let server = conn.server
        let connectionId = conn.connectionId
        let did = deviceId
        let proof = proofFor(id)
        if conn.hasLiveSession {
            store.markSeen(id, at: now())
        }
        conn.markDisconnected()
        guard let connectionId else { return pendingScreenStop }
        let http = http
        return Task.detached(priority: .userInitiated) {
            await pendingScreenStop?.value
            await http.deleteSession(ip: server.ip, port: server.httpPort, connectionId: connectionId, deviceId: did, hmacProof: proof)
        }
    }

    /// Forget self-unpairs on the satellite (`DELETE /api/pair`) before the
    /// key is dropped, because the proof needs the key; then the row, the
    /// key, the pin, the catalog and every retry marker go.
    func forget(id: String) {
        let cached = knownServer(id)
        dropPairing(id)
        selfUnpair(id)
        disconnect(id: id)
        store.forget(id)
        screenGrants.forget(id)
        refreshRemembered()
        connections.removeValue(forKey: id)
        removeCachedServer(id: id, server: cached)
        motionStatus.clearConnection(id)
        catalogs.removeValue(forKey: id)
        capabilities.removeValue(forKey: id)
        clearStale(id)
        clearRetry(id)
        onPoolChanged?()
    }

    // MARK: - Auth material

    /// The stored pairing key as raw bytes, or nil when absent or malformed.
    func pairingKeyData(for id: String) -> Data? {
        guard let hex = store.sharedKey(for: id), hex.count == 64,
              let data = hexToBytes(hex), data.count == 32 else { return nil }
        return data
    }

    /// The `X-Hmac-Proof` header value; empty when no key is stored.
    func proofFor(_ id: String) -> String {
        guard let key = pairingKeyData(for: id) else { return "" }
        return SessionCrypto.hmacProofHex(pairingKey: key, deviceId: deviceId)
    }

    /// The one funnel for every trust revocation (a terminal 401, a
    /// close-notify with the `unpaired` reason): drop only the key, park the
    /// row on "Needs pairing", tear the session and stop the retry curve.
    func handleTerminalAuth(_ id: String, loud: Bool) {
        store.forgetKey(for: id)
        markStale(id)
        clearRetry(id)
        connections[id]?.markDisconnected()
        onConnectionDropped?(id)
        if loud {
            emit(.failure(serverId: id, .repairNeeded, attempt: .own))
        }
    }

    package func remembered() -> [RememberedWifi] {
        rememberedServers
    }
}
