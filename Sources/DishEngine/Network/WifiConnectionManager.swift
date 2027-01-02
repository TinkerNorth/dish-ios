// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation
import Observation

/// Thin `@MainActor` Satellite pool facade composing `SatelliteAuthContext`,
/// `SatelliteDiscoveryCoordinator`, `SatellitePairingCoordinator`,
/// `SatelliteSessionCoordinator`, `SatelliteSlotSyncCoordinator`, and
/// `SatelliteReconnectScheduler`.
@MainActor
@Observable
package final class WifiConnectionManager: SatellitePairingHost, SatelliteSessionHost {
    package typealias ContinuousDiscoveryHandle = SatelliteContinuousDiscoveryHandle
    package typealias DiscoveryPaths = SatelliteDiscoveryPaths
    package typealias ScanResult = SatelliteScanResult
    package typealias ApprovalPolling = SatelliteApprovalPolling
    typealias ScanTrigger = SatelliteScanTrigger
    typealias RetryState = SatelliteRetryState
    typealias SessionGrant = SatelliteSessionGrant
    typealias OpenOutcome = SatelliteOpenOutcome
    typealias OfferStep = SatelliteOfferStep

    package private(set) var connections: [String: WifiConnection] = [:]
    package private(set) var rememberedServers: [RememberedWifi] = [] {
        didSet {
            rememberedById = Dictionary(rememberedServers.map { ($0.id, $0) }) { first, _ in first }
        }
    }

    @ObservationIgnored private var rememberedById: [String: RememberedWifi] = [:]
    @ObservationIgnored private let gapStore: SatellitePairingGaps
    @ObservationIgnored let auth: SatelliteAuthContext
    @ObservationIgnored let discoveryCoordinator: SatelliteDiscoveryCoordinator
    @ObservationIgnored let pairingCoordinator: SatellitePairingCoordinator
    @ObservationIgnored let sessionCoordinator: SatelliteSessionCoordinator
    @ObservationIgnored let slotSync: SatelliteSlotSyncCoordinator
    @ObservationIgnored let reconnectScheduler: SatelliteReconnectScheduler
    @ObservationIgnored package let screenGrants: ScreenGrantStore
    @ObservationIgnored let now: @MainActor () -> Date
    @ObservationIgnored let tickIntervalNs: UInt64
    @ObservationIgnored private var callbacks = Callbacks()
    @ObservationIgnored package lazy var screenRestGateway = WifiScreenRestGateway(
        wifi: self,
        screenClient: SatelliteScreenHTTPClient(transport: auth.httpTransport),
        multiStreamClient: SatelliteMultiStreamHTTPClient(transport: auth.httpTransport)
    )

    private struct Callbacks {
        var onEvent: (@MainActor (ConnectionEvent) -> Void)?
        var onSlotRegistrationFailed: (@MainActor (String) -> Void)?
        var onSlotApplied: (@MainActor (String, String) -> Void)?
        var onClientChanged: (@MainActor () -> Void)?
        var onPoolChanged: (@MainActor () -> Void)?
        var onScreenGrantChanged: (@MainActor (String, Bool, String?) -> Void)?
        var onScreenEpochNoticed: (@MainActor (String, UInt32) -> Void)?
        var onConnectionDropped: (@MainActor (String) -> Void)?
    }

    package init(
        store: ConnectionStore,
        deviceName: @escaping @MainActor () -> String,
        approvalPolling: ApprovalPolling = .standard,
        discovery: DiscoveryPaths,
        now: @escaping @MainActor () -> Date = Date.init,
        tickIntervalNs: UInt64 = 1_000_000_000,
        confirmedPairingKeyIds: Set<String>? = nil,
        makeTicker: @escaping TickerFactory
    ) {
        let authCtx = SatelliteAuthContext(store: store, deviceName: deviceName)
        let grants = store.makeScreenGrantStore()
        let sync = SatelliteSlotSyncCoordinator(auth: authCtx)
        let initialRemembered = store.remembered()
        auth = authCtx
        gapStore = SatellitePairingGaps(store: store, remembered: initialRemembered, confirmedKeyIds: confirmedPairingKeyIds)
        screenGrants = grants
        slotSync = sync
        discoveryCoordinator = SatelliteDiscoveryCoordinator(discovery: discovery, store: store)
        pairingCoordinator = SatellitePairingCoordinator(auth: authCtx, approvalPolling: approvalPolling, makeTicker: makeTicker)
        sessionCoordinator = SatelliteSessionCoordinator(auth: authCtx, screenGrants: grants, slotSync: sync, now: now)
        reconnectScheduler = SatelliteReconnectScheduler(store: store, now: now, makeTicker: makeTicker)
        self.now = now
        self.tickIntervalNs = tickIntervalNs
        rememberedServers = initialRemembered
        rememberedById = Dictionary(initialRemembered.map { ($0.id, $0) }) { first, _ in first }
        store.warmKeyCache(ids: initialRemembered.map(\.id))
        wireCollaborators()
    }

    private func wireCollaborators() {
        pairingCoordinator.host = self
        sessionCoordinator.host = self
        discoveryCoordinator.onAdopted = { [weak self] merged in
            guard let self else { return }
            gapStore.reconcileDiscovered(Set(merged.map(\.id)))
            refreshRemembered()
            for server in merged {
                guard let conn = connections[server.id], conn.state == .idle else { continue }
                conn.updateServer(server)
            }
        }
        discoveryCoordinator.onScanFailed = { [weak self] failure in
            self?.emit(.scanFailed(failure))
        }
        slotSync.onSlotApplied = { [weak self] connId, slotId in
            self?.callbacks.onSlotApplied?(connId, slotId)
        }
        slotSync.onSlotNotApplied = { [weak self] slotId, id in
            self?.reportSlotNotApplied(slotId, on: id)
        }
        slotSync.onTerminalAuth = { [weak self] id, loud in
            self?.handleTerminalAuth(id, loud: loud)
        }
        slotSync.onRefreshTypes = { [weak self] conn, id in
            self?.sessionCoordinator.refreshControllerTypes(conn, id: id)
        }
        slotSync.onHealMouseGrant = { [weak self] conn in
            await self?.sessionCoordinator.rekeySession(conn)
        }
    }

    // MARK: - Pool State & Encapsulated Mutations

    func get(_ id: String) -> WifiConnection? {
        connections[id]
    }

    func connection(for id: String) -> WifiConnection? {
        connections[id]
    }

    func rememberedServer(id: String) -> RememberedWifi? {
        guard !rememberedServers.isEmpty else { return nil }
        return rememberedById[id]
    }

    package var pairingGaps: [String: PairingGap] {
        gapStore.all
    }

    package var staleSatelliteIds: Set<String> {
        gapStore.persistedRefusals
    }

    func refreshRemembered() {
        let rows = auth.store.remembered()
        if rows != rememberedServers {
            rememberedServers = rows
        }
        gapStore.refreshPersisted(for: rememberedServers)
    }

    func notePairingGap(_ gap: PairingGap, for id: String) {
        gapStore.note(gap, for: id)
    }

    func clearPairingGap(_ id: String) {
        gapStore.clear(id)
    }

    func markStale(_ id: String) {
        gapStore.note(.refused, for: id)
    }

    func migratePairingGap(from oldId: String, to newId: String) {
        gapStore.migrate(from: oldId, to: newId)
    }

    func register(_ conn: WifiConnection) {
        discoveryCoordinator.cacheServer(conn.server)
        connections[conn.id] = conn
        conn.onTopologyChanged = { [weak self, weak conn] in
            guard let self, let conn else { return }
            Task { await self.slotSync.syncSlots(conn) }
        }
        conn.onRekeyNeeded = { [weak self, weak conn] in
            guard let self, let conn else { return }
            Task { await self.sessionCoordinator.rekeySession(conn) }
        }
        conn.onClientChanged = { [weak self] in self?.callbacks.onClientChanged?() }
        conn.onScreenStateNotice = { [weak self, id = conn.id] epoch in
            self?.callbacks.onScreenEpochNoticed?(id, epoch)
        }
        callbacks.onPoolChanged?()
    }

    func removeConnection(for id: String) {
        connections.removeValue(forKey: id)
    }

    func emit(_ event: ConnectionEvent) {
        callbacks.onEvent?(event)
    }

    func notifyPoolChanged() {
        callbacks.onPoolChanged?()
    }

    func notifyConnectionDropped(_ id: String) {
        callbacks.onConnectionDropped?(id)
    }

    func notifyScreenGrantChanged(id: String, granted: Bool, denyReason: String?) {
        callbacks.onScreenGrantChanged?(id, granted, denyReason)
    }

    func reportSlotNotApplied(_ slotId: String, on id: String) {
        emit(.failure(serverId: id, .controllerNotApplied, attempt: .own))
        callbacks.onSlotRegistrationFailed?(slotId)
    }

    private func readCallback<T>(_ read: (Callbacks) -> T) -> T {
        read(callbacks)
    }

    private func updateCallback(_ mutate: (inout Callbacks) -> Void) {
        mutate(&callbacks)
    }
}

extension WifiConnectionManager {

    // MARK: - Projected Properties & Callbacks

    package var discoveredServers: [DiscoveredServer] {
        get { discoveryCoordinator.discoveredServers }
        set { discoveryCoordinator.discoveredServers = newValue }
    }

    package var isScanning: Bool {
        discoveryCoordinator.isScanning
    }

    package var isContinuousDiscoveryActive: Bool {
        discoveryCoordinator.isContinuousDiscoveryActive
    }

    package var localNetworkDenied: Bool? {
        discoveryCoordinator.localNetworkDenied
    }

    package var pairingInFlight: Set<String> {
        pairingCoordinator.pairingInFlight
    }

    package var pairingAttempts: PairingAttempts {
        pairingCoordinator.pairingAttempts
    }

    package var motionStatus: MotionBackendStatusStore {
        slotSync.motionStatus
    }

    var store: ConnectionStore {
        auth.store
    }

    var deviceName: @MainActor () -> String {
        auth.deviceName
    }

    var deviceId: String {
        auth.deviceId
    }

    var http: SatelliteControlHTTPClient {
        auth.http
    }

    var approvalPolling: ApprovalPolling {
        pairingCoordinator.approvalPolling
    }

    var approvalPolls: [String: Task<Void, Never>] {
        pairingCoordinator.approvalPolls
    }

    var pinSubmissions: [String: Task<Void, Never>] {
        pairingCoordinator.pinSubmissions
    }

    var connectTasks: [String: Task<Void, Never>] {
        pairingCoordinator.connectTasks
    }

    var retry: [String: RetryState] {
        get { reconnectScheduler.retry }
        set { reconnectScheduler.retry = newValue }
    }

    var armedRetryIdsForTesting: Set<String> {
        reconnectScheduler.armedRetryIdsForTesting
    }

    var pendingBackgroundStops: [String: Task<Void, Never>] {
        get { reconnectScheduler.pendingBackgroundStops }
        set { reconnectScheduler.pendingBackgroundStops = newValue }
    }

    var catalogs: [String: CatalogDTO] {
        sessionCoordinator.catalogs
    }

    var capabilities: [String: ServerCapabilitiesDTO] {
        sessionCoordinator.capabilities
    }

    var snapshotTimeoutSeconds: TimeInterval {
        get { sessionCoordinator.snapshotTimeoutSeconds }
        set { sessionCoordinator.snapshotTimeoutSeconds = newValue }
    }

    var onEvent: (@MainActor (ConnectionEvent) -> Void)? {
        get { readCallback(\.onEvent) }
        set { updateCallback { $0.onEvent = newValue } }
    }

    var onSlotRegistrationFailed: (@MainActor (String) -> Void)? {
        get { readCallback(\.onSlotRegistrationFailed) }
        set { updateCallback { $0.onSlotRegistrationFailed = newValue } }
    }

    var onSlotApplied: (@MainActor (String, String) -> Void)? {
        get { readCallback(\.onSlotApplied) }
        set { updateCallback { $0.onSlotApplied = newValue } }
    }

    var onClientChanged: (@MainActor () -> Void)? {
        get { readCallback(\.onClientChanged) }
        set { updateCallback { $0.onClientChanged = newValue } }
    }

    var onPoolChanged: (@MainActor () -> Void)? {
        get { readCallback(\.onPoolChanged) }
        set { updateCallback { $0.onPoolChanged = newValue } }
    }

    var onScreenGrantChanged: (@MainActor (String, Bool, String?) -> Void)? {
        get { readCallback(\.onScreenGrantChanged) }
        set { updateCallback { $0.onScreenGrantChanged = newValue } }
    }

    var onScreenEpochNoticed: (@MainActor (String, UInt32) -> Void)? {
        get { readCallback(\.onScreenEpochNoticed) }
        set { updateCallback { $0.onScreenEpochNoticed = newValue } }
    }

    var onConnectionDropped: (@MainActor (String) -> Void)? {
        get { readCallback(\.onConnectionDropped) }
        set { updateCallback { $0.onConnectionDropped = newValue } }
    }

    var onLocalNetworkDenied: (@MainActor () -> Void)? {
        get { discoveryCoordinator.onLocalNetworkDenied }
        set { discoveryCoordinator.onLocalNetworkDenied = newValue }
    }
}
