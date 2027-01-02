// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation

/// Projected collaborator properties, lifecycle flows, address migration, and
/// forget teardown on `WifiConnectionManager`.
extension WifiConnectionManager {

    // MARK: - Pool, Auth & Discovery Delegation

    func isDiscovered(_ id: String) -> Bool {
        discoveryCoordinator.isDiscovered(id)
    }

    func cacheServer(_ server: DiscoveredServer) {
        discoveryCoordinator.cacheServer(server)
    }

    package func knownServer(_ id: String) -> DiscoveredServer? {
        connections[id]?.server
            ?? discoveryCoordinator.discoveredServers.first { $0.id == id }
            ?? rememberedServers.first { $0.id == id }?.toDiscovered()
            ?? discoveryCoordinator.serverCache[id]
    }

    func pooledConnection(for server: DiscoveredServer) -> WifiConnection {
        auth.forgottenHosts.clear(server.ip)
        discoveryCoordinator.cacheServer(server)
        let id = WifiConnection.idFor(server)
        if let existing = connections[id] {
            return existing
        }
        let fresh = WifiConnection(id: id, server: server, tickIntervalNs: tickIntervalNs)
        register(fresh)
        return fresh
    }

    func pooledConnection(id: String) -> WifiConnection? {
        connections[id] ?? knownServer(id).map(pooledConnection(for:))
    }

    func startContinuousDiscovery() {
        discoveryCoordinator.startContinuousDiscovery()
    }

    func stopContinuousDiscovery() {
        discoveryCoordinator.stopContinuousDiscovery()
    }

    func restartContinuousDiscoveryIfActive() {
        discoveryCoordinator.restartContinuousDiscoveryIfActive()
    }

    func startDiscovery(trigger: ScanTrigger = .user, finished: (@MainActor () -> Void)? = nil) {
        discoveryCoordinator.startDiscovery(trigger: trigger, finished: finished)
    }

    func pairingKeyData(for id: String) -> Data? {
        auth.pairingKeyData(for: id)
    }

    func proofFor(_ id: String) -> String {
        auth.proofFor(id)
    }

    package func remembered() -> [RememberedWifi] {
        rememberedServers
    }

    package func setClientFormFactor(_ formFactor: String) {
        auth.http.setClientFormFactor(formFactor)
    }

    func speaksProtocol8(for id: String) -> Bool {
        guard let conn = connections[id] else { return false }
        return ProtocolConstants.settledSpeaksV8(conn.settledProtocolVersion)
    }

    // MARK: - Pairing, Session & Slot Delegation

    func pairWithPin(_ server: DiscoveredServer, pin: String) {
        pairingCoordinator.pairWithPin(server, pin: pin)
    }

    func pairWithClientPin(_ server: DiscoveredServer, clientPin: String) {
        pairingCoordinator.pairWithClientPin(server, clientPin: clientPin)
    }

    func cancelApproval(_ id: String) {
        pairingCoordinator.cancelApproval(id)
    }

    func cancelConnectTask(_ id: String) {
        pairingCoordinator.cancelConnectTask(id)
    }

    func openSession(conn: WifiConnection, server: DiscoveredServer, intent: ConnectIntent) async {
        await sessionCoordinator.openSession(conn: conn, server: server, intent: intent)
    }

    func settleOffer(_ conn: WifiConnection, offered: Int, supported: Int, supportedMin: Int) -> OfferStep {
        sessionCoordinator.settleOffer(conn, offered: offered, supported: supported, supportedMin: supportedMin)
    }

    func lowerOfferOrFail(_ conn: WifiConnection, intent: ConnectIntent, offered: Int, supported: Int, supportedMin: Int) -> Bool {
        sessionCoordinator.lowerOfferOrFail(conn, intent: intent, offered: offered, supported: supported, supportedMin: supportedMin)
    }

    func cacheCatalog(_ catalog: CatalogDTO, for id: String) {
        sessionCoordinator.cacheCatalog(catalog, for: id)
    }

    func resolveControllerType(for id: String, emulateAs pad: EmulatedPad) -> Int {
        sessionCoordinator.resolveControllerType(for: id, emulateAs: pad)
    }

    func fetchCapabilities(id: String, server: DiscoveredServer) async {
        await sessionCoordinator.fetchCapabilities(id: id, server: server)
    }

    func rekeySession(_ conn: WifiConnection) async {
        await sessionCoordinator.rekeySession(conn)
    }

    func runReconcile(_ conn: WifiConnection) async {
        await sessionCoordinator.runReconcile(conn)
    }

    func syncSlots(_ conn: WifiConnection) async {
        await slotSync.syncSlots(conn)
    }

    func resendSlot(_ slotId: String, on conn: WifiConnection) async {
        await slotSync.resendSlot(slotId, on: conn)
    }

    func recordSessionSlots(
        _ controllers: [ControllerApplyDto],
        sent: SatelliteSlotTable,
        on conn: WifiConnection,
        registering: Set<Int> = []
    ) -> Set<Int> {
        slotSync.recordSessionSlots(controllers, sent: sent, on: conn, registering: registering)
    }

    func recordSlotOutcome(_ applied: ControllerApplyDto?, index: Int, conn: WifiConnection) {
        slotSync.recordSlotOutcome(applied, index: index, conn: conn)
    }

    func recordSessionBackend(_ controllers: [ControllerApplyDto], on conn: WifiConnection) {
        slotSync.recordSessionBackend(controllers, on: conn)
    }

    func connectionDiagnostics(_ id: String) async -> SnapshotReply? {
        await sessionCoordinator.connectionDiagnostics(id)
    }

    func capabilitiesFacts(_ id: String) -> SatelliteCapabilitiesFacts? {
        sessionCoordinator.capabilitiesFacts(id)
    }

    // MARK: - Connect, Disconnect, Reconnect, Address Edit & Forget

    func connect(to server: DiscoveredServer, intent: ConnectIntent = .userInitiated) {
        auth.forgottenHosts.clear(server.ip)
        let id = WifiConnection.idFor(server)
        if intent == .userInitiated {
            reconnectScheduler.clearRetry(id)
        }
        if let existing = connections[id], existing.hasSession {
            existing.updateServer(server)
            return
        }
        let conn = pooledConnection(for: server)
        conn.updateServer(server)
        conn.markConnecting()
        pairingCoordinator.startConnectTask(for: conn, server: server, intent: intent)
    }

    func emitFailure(_ id: String, _ intent: ConnectIntent, _ failure: ConnectionFailure) {
        emit(.failure(serverId: id, failure, attempt: attemptKind(intent)))
    }

    @discardableResult
    func disconnect(id: String, suppressAutoReconnect: Bool = false) -> Task<Void, Never>? {
        pairingCoordinator.cancelConnectTask(id)
        pairingCoordinator.dropPairing(id)
        if suppressAutoReconnect {
            reconnectScheduler.suppressRetry(id)
        } else {
            reconnectScheduler.clearRetry(id)
        }
        let pendingScreenStop = reconnectScheduler.pendingBackgroundStops.removeValue(forKey: id)
        guard let conn = connections[id] else { return pendingScreenStop }
        let server = conn.server
        let connectionId = conn.connectionId
        let did = auth.deviceId
        let proof = auth.proofFor(id)
        if conn.hasLiveSession {
            auth.store.markSeen(id, at: now())
        }
        conn.markDisconnected()
        guard let connectionId else { return pendingScreenStop }
        let http = auth.http
        return Task.detached(priority: .userInitiated) {
            await pendingScreenStop?.value
            await http.deleteSession(ip: server.ip, port: server.httpPort, connectionId: connectionId, deviceId: did, hmacProof: proof)
        }
    }

    func handleTerminalAuth(_ id: String, loud: Bool) {
        auth.store.forgetKey(for: id)
        notePairingGap(.refused, for: id)
        reconnectScheduler.clearRetry(id)
        connections[id]?.markDisconnected()
        notifyConnectionDropped(id)
        if loud {
            emit(.failure(serverId: id, .repairNeeded, attempt: .own))
        }
    }

    func makeHooks(id: String) -> SessionHooks {
        var hooks = SessionHooks()
        hooks.onDead = { [weak self] in self?.handleDead(id) }
        hooks.onClose = { [weak self] reasonByte in self?.handleClose(id, reasonByte: reasonByte) }
        hooks.reconcile = { [weak self] in
            guard let self, let conn = connections[id] else { return }
            conn.setReconcileInFlight(true)
            Task { await self.sessionCoordinator.runReconcile(conn) }
        }
        return hooks
    }

    func handleDead(_ id: String) {
        guard let conn = connections[id] else { return }
        reconnectScheduler.handleDead(
            id: id,
            conn: conn,
            onDropped: { notifyConnectionDropped($0) },
            onEvent: { emit($0) },
            onRetry: { [weak self] retryId in self?.fireRetry(retryId) }
        )
    }

    func handleClose(_ id: String, reasonByte: UInt8) {
        guard let conn = connections[id] else { return }
        reconnectScheduler.handleClose(
            id: id,
            reasonByte: reasonByte,
            conn: conn,
            onTerminalAuth: { handleTerminalAuth($0, loud: $1) },
            onDropped: { notifyConnectionDropped($0) },
            onEvent: { emit($0) },
            onRetry: { [weak self] retryId in self?.fireRetry(retryId) }
        )
    }

    func scheduleRetry(_ id: String) {
        reconnectScheduler.scheduleRetry(id) { [weak self] retryId in self?.fireRetry(retryId) }
    }

    func clearRetry(_ id: String) {
        reconnectScheduler.clearRetry(id)
    }

    func retryRemainingSeconds(for id: String) -> Int? {
        reconnectScheduler.retryRemainingSeconds(for: id)
    }

    func autoReconnectAll() {
        reconnectScheduler.autoReconnectAll(
            remembered: rememberedServers,
            connectionFor: { connections[$0] },
            skip: { pairingGaps[$0] != nil },
            connect: { connect(to: $0, intent: .autoReconnect) }
        )
    }

    func resumeInForeground() {
        reconnectScheduler.resumeInForeground(
            remembered: rememberedServers,
            connectionFor: { connections[$0] },
            skip: { pairingGaps[$0] != nil },
            connect: { connect(to: $0, intent: .autoReconnect) }
        )
    }

    func closeSessionsForBackground(excluding keptIds: Set<String> = [], onComplete: (@MainActor () -> Void)? = nil) {
        let openIds = connections.values.filter { $0.hasSession && !keptIds.contains($0.id) }.map(\.id)
        reconnectScheduler.closeSessionsForBackground(
            openIds: openIds,
            excluding: keptIds,
            disconnect: { disconnect(id: $0, suppressAutoReconnect: false) },
            onComplete: onComplete
        )
    }

    @discardableResult
    func updateRememberedAddress(id: String, ip: String, httpPort: Int, pairPort: Int, udpPort: Int) -> String? {
        let list = auth.store.remembered()
        guard let old = list.first(where: { $0.id == id }) else { return nil }
        let targetId = old.machineId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "wifi:\(ip):\(udpPort)" : old.id
        if targetId != id, list.contains(where: { $0.id == targetId }) {
            return nil
        }
        let existing = connections[id]
        let wasUp = existing?.hasSession ?? false
        reconnectScheduler.tearDownForAddressEdit(
            id: id,
            oldIp: old.ip,
            newIp: ip,
            existing: existing,
            disconnect: { _ = disconnect(id: $0) },
            cancelAndDropPairing: {
                pairingCoordinator.cancelConnectTask($0)
                pairingCoordinator.dropPairing($0)
            }
        )
        guard let updated = auth.store.updateAddress(id: id, ip: ip, httpPort: httpPort, pairPort: pairPort, udpPort: udpPort) else {
            return nil
        }
        let newId = updated.id
        refreshRemembered()
        discoveryCoordinator.removeDiscovered(matching: [id, newId])
        let server = updated.toDiscovered()
        if newId != id {
            migrateRememberedConnection(from: id, to: newId, server: server, existing: existing, wasUp: wasUp)
        } else {
            existing?.updateServer(server)
            if wasUp {
                connect(to: server, intent: .userInitiated)
            }
        }
        notifyPoolChanged()
        return newId
    }

    func forget(id: String) {
        let cached = knownServer(id)
        let endpoint = reconnectScheduler.rememberedEndpoint(id: id, pooled: connections[id], cached: rememberedServer(id: id))
        let otherUsesIp = endpoint.map { ep in
            auth.store.remembered().contains { $0.id != id && $0.ip == ep.ip }
                || connections.values.contains { $0.id != id && $0.server.ip == ep.ip }
        } ?? false
        let teardown = auth.captureForgetTeardown(
            id: id,
            endpoint: endpoint,
            otherUsesIp: otherUsesIp,
            connectionId: connections[id]?.connectionId,
            pendingScreenStop: reconnectScheduler.pendingBackgroundStops.removeValue(forKey: id)
        )
        pairingCoordinator.cancelConnectTask(id)
        pairingCoordinator.dropPairing(id)
        if let conn = connections[id] {
            if conn.hasLiveSession {
                auth.store.markSeen(id, at: now())
            }
            conn.markDisconnected()
        }
        auth.store.forget(id)
        screenGrants.forget(id)
        refreshRemembered()
        removeConnection(for: id)
        discoveryCoordinator.removeCachedServer(id: id, server: cached)
        slotSync.motionStatus.clearConnection(id)
        sessionCoordinator.forgetMetadata(for: id)
        clearPairingGap(id)
        reconnectScheduler.clearRetry(id)
        notifyPoolChanged()
        auth.sendForgetTeardown(teardown)
    }

    nonisolated static func classifyOpen(_ resp: SessionResponse) -> OpenOutcome {
        SatelliteSessionCodec.classifyOpen(resp)
    }

    nonisolated static func sessionMaterial(tokenHex: String, saltHex: String, pairingKey: Data) -> (token: UInt32, key: SymmetricKey)? {
        SatelliteSessionCodec.sessionMaterial(tokenHex: tokenHex, saltHex: saltHex, pairingKey: pairingKey)
    }

    nonisolated static func versionFailure(for verdict: ProtocolVerdict) -> ConnectionFailure {
        SatelliteSessionCodec.versionFailure(for: verdict)
    }

    private func fireRetry(_ id: String) {
        guard let conn = connections[id], conn.state == .idle || conn.state == .stale else { return }
        connect(to: conn.server, intent: .retryAfterDeath)
    }

    private func migrateRememberedConnection(
        from oldId: String,
        to newId: String,
        server: DiscoveredServer,
        existing: WifiConnection?,
        wasUp: Bool
    ) {
        migratePairingGap(from: oldId, to: newId)
        sessionCoordinator.migrateMetadata(from: oldId, to: newId)
        slotSync.motionStatus.migrateConnection(from: oldId, to: newId)
        screenGrants.migrate(from: oldId, to: newId)
        if let existing {
            removeConnection(for: oldId)
            let fresh = WifiConnection(id: newId, server: server, tickIntervalNs: tickIntervalNs)
            fresh.adoptMigratedState(from: existing)
            register(fresh)
            if wasUp {
                connect(to: server, intent: .userInitiated)
            }
        }
    }
}
