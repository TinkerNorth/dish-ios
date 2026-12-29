// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Synchronization

/// Hosts whose presented TLS certificate mismatched the stored TOFU pin, or
/// hosts recently forgotten whose stale in-flight requests must never re-pin.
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

    func contains(_ host: String) -> Bool {
        hosts.withLock { $0.contains(host) }
    }

    func clear(_ host: String) {
        hosts.withLock { _ = $0.remove(host) }
    }
}

extension WifiConnectionManager {

    /// Per-connection reconnect throttle. `suppressed` parks a connection out
    /// of every silent retry: a session the satellite replaced belongs to a
    /// newer owner, and only the user lifts that.
    struct RetryState {
        var attempt = 0
        var nextRetryAtMs: Int64 = 0
        var suppressed = false
    }

    static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    // MARK: - Hooks a live session calls out through

    func makeHooks(id: String) -> SessionHooks {
        var hooks = SessionHooks()
        hooks.onDead = { [weak self] in
            self?.handleDead(id)
        }
        hooks.onClose = { [weak self] reasonByte in
            self?.handleClose(id, reasonByte: reasonByte)
        }
        hooks.reconcile = { [weak self] in
            self?.startReconcile(id)
        }
        return hooks
    }

    // MARK: - Death and close

    /// Heartbeat death parks the row on the "Unsteady" window and the retry
    /// rides the backoff curve. A session that never heard one ack is a data
    /// path the network blocks, which the rows name.
    func handleDead(_ id: String) {
        guard let conn = connections[id] else { return }
        let neverAnswered = conn.latencySamples == 0
        store.markSeen(id, at: now())
        conn.parkStaleAwaitingRetry()
        onConnectionDropped?(id)
        if neverAnswered {
            emit(.failure(serverId: id, .dataPathBlocked, attempt: .silent))
        }
        scheduleRetry(id)
    }

    /// An authenticated close-notify, mapped through the pure reducer: trust
    /// revoked drops the key and tells the user; a replaced session stays
    /// down until the user acts; a shutdown or kick re-enters the backoff.
    func handleClose(_ id: String, reasonByte: UInt8) {
        guard let conn = connections[id] else { return }
        switch closeAction(forReasonByte: reasonByte) {
        case .dropKeyAndStale:
            handleTerminalAuth(id, loud: true)
        case .stayDown:
            conn.markDisconnected()
            onConnectionDropped?(id)
            suppressRetry(id)
            let isKicked = CloseReason(rawValue: reasonByte) == .kicked
            emit(.failure(
                serverId: id,
                isKicked ? .disconnectedOnPC : .sessionReplaced,
                attempt: isKicked ? .own : .silent
            ))
        case .backoffRetry:
            conn.parkStaleAwaitingRetry()
            onConnectionDropped?(id)
            emit(.failure(serverId: id, .satelliteStopped, attempt: .silent))
            scheduleRetry(id)
        }
    }

    // MARK: - Reconcile

    /// The single-flight guard flips with the trigger, on the main actor, so
    /// the next alive tick cannot launch a second GET.
    private func startReconcile(_ id: String) {
        guard let conn = connections[id] else { return }
        conn.setReconcileInFlight(true)
        Task { await runReconcile(conn) }
    }

    /// The enriched ack said the applied topology drifted: GET the
    /// authoritative view, adopt the epoch when it still matches what we
    /// want, else re-PUT the whole desired state through the normal open.
    func runReconcile(_ conn: WifiConnection) async {
        guard conn.hasLiveSession, let connectionId = conn.connectionId else {
            conn.setReconcileInFlight(false)
            return
        }
        let server = conn.server
        let revision = conn.sessionRevision
        let view = await http.getSession(
            ip: server.ip,
            port: server.httpPort,
            connectionId: connectionId,
            deviceId: deviceId,
            hmacProof: proofFor(conn.id)
        )
        guard conn.sessionRevision == revision else { return }
        conn.setReconcileInFlight(false)
        if view.unauthorized || view.verdict == .unauthorized {
            handleTerminalAuth(conn.id, loud: false)
            return
        }
        guard view.reachable, conn.hasLiveSession else { return }
        await converge(conn, to: view, server: server)
    }

    /// A drift that still matches the desire adopts the satellite's epoch;
    /// any other re-PUTs the whole desired state.
    private func converge(_ conn: WifiConnection, to view: SessionViewDto, server: DiscoveredServer) async {
        let applied = view.controllers.map(appliedSlot)
        let benignDrift = appliedMatchesDesired(desired: conn.desiredSlots(), applied: applied)
        if benignDrift {
            conn.setLastAppliedEpoch(view.epoch)
            let previousScreen = (conn.screenGranted, conn.screenDenyReason)
            applyScreenGrant(view.screen, to: conn, serverId: conn.id)
            if previousScreen.0 != conn.screenGranted || previousScreen.1 != conn.screenDenyReason {
                onScreenGrantChanged?(conn.id, conn.screenGranted, conn.screenDenyReason)
            }
            if view.mouseControl.granted != conn.wantsMouseControl {
                await rekeySession(conn)
            }
            return
        }
        conn.markDisconnected()
        conn.markConnecting()
        await openSession(conn: conn, server: server, intent: .retryAfterDeath)
    }

    private func appliedSlot(_ dto: SessionViewControllerDto) -> AppliedSlot {
        AppliedSlot(
            ctrlIdx: UInt8(truncatingIfNeeded: dto.ctrlIdx),
            appliedType: UInt8(truncatingIfNeeded: dto.appliedType),
            active: dto.active
        )
    }

    // MARK: - Backoff

    /// Arm the next silent retry on the exponential curve. Re-scheduling,
    /// suppression and a user connect each supersede the armed task.
    func scheduleRetry(_ id: String) {
        var state = retry[id] ?? RetryState()
        if state.suppressed {
            return
        }
        state.attempt += 1
        let delayMs = backoffDelayMs(attempt: state.attempt)
        state.nextRetryAtMs = Self.nowMs() + Int64(delayMs)
        retry[id] = state
        retryTasks[id]?.cancel()
        retryTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
            guard !Task.isCancelled, let self else { return }
            fireRetry(id)
        }
    }

    private func fireRetry(_ id: String) {
        retryTasks[id] = nil
        guard retry[id]?.suppressed != true, let conn = connections[id], conn.state == .idle || conn.state == .stale else { return }
        connect(to: conn.server, intent: .retryAfterDeath)
    }

    func suppressRetry(_ id: String) {
        retryTasks[id]?.cancel()
        retryTasks[id] = nil
        retry[id] = RetryState(attempt: 0, nextRetryAtMs: 0, suppressed: true)
    }

    func clearRetry(_ id: String) {
        retryTasks[id]?.cancel()
        retryTasks[id] = nil
        retry[id] = nil
    }

    /// Seconds left until the next scheduled retry for `id`; nil if none armed.
    func retryRemainingSeconds(for id: String) -> Int? {
        guard let state = retry[id], !state.suppressed, state.nextRetryAtMs > 0 else { return nil }
        let deltaMs = state.nextRetryAtMs - Self.nowMs()
        guard deltaMs > 0 else { return nil }
        return Int((deltaMs + 999) / 1000)
    }

    // MARK: - Reconnect sweeps

    /// Reconnect every remembered satellite that is resting and whose retry
    /// is due. Silent by intent.
    func autoReconnectAll() {
        let nowMs = Self.nowMs()
        for remembered in rememberedServers where isResting(remembered.id) {
            if let throttle = retry[remembered.id], throttle.suppressed || nowMs < throttle.nextRetryAtMs {
                continue
            }
            connect(to: remembered.toDiscovered(), intent: .autoReconnect)
        }
    }

    private func isResting(_ id: String) -> Bool {
        guard let existing = connections[id] else { return true }
        return existing.state == .idle || existing.state == .stale
    }

    /// The app is leaving the foreground: every session not listed in
    /// `excluding` (e.g., one holding background PC sound alone) closes the
    /// graceful way without suppressing foreground auto-reconnect. Any queued
    /// `POST /api/screen` stop for a session finishes BEFORE `DELETE /api/connections/{id}`.
    func closeSessionsForBackground(
        excluding keptIds: Set<String> = [],
        onComplete: (@MainActor () -> Void)? = nil
    ) {
        let open = connections.values.filter { $0.hasSession && !keptIds.contains($0.id) }.map(\.id)
        var tasks: [Task<Void, Never>] = []
        for id in open.sorted() {
            if let task = disconnect(id: id, suppressAutoReconnect: false) {
                tasks.append(task)
            }
        }
        for id in Array(pendingBackgroundStops.keys) where !keptIds.contains(id) {
            if let task = pendingBackgroundStops.removeValue(forKey: id) {
                tasks.append(task)
            }
        }
        guard let onComplete else { return }
        if tasks.isEmpty {
            onComplete()
            return
        }
        let pending = tasks
        Task { @MainActor in
            for task in pending {
                await task.value
            }
            onComplete()
        }
    }

    /// Back in the foreground: sockets may be dead and addresses moved, so
    /// resting rows reconnect now instead of waiting out the backoff curve.
    /// Suppressed rows (a session the satellite replaced) stay parked.
    func resumeInForeground() {
        for (id, state) in retry where !state.suppressed {
            clearRetry(id)
        }
        autoReconnectAll()
    }

    /// Updates a remembered satellite's address and ports cleanly, pre-checking
    /// target id collisions, tearing down any active session before mutating the
    /// store (without firing a TOFU-pinning DELETE to an evicted host IP),
    /// migrating legacy `wifi:<ip>:<udpPort>` state, pruning stale Bonjour
    /// entries, and reconnecting if a session was active.
    @discardableResult
    func updateRememberedAddress(id: String, ip: String, httpPort: Int, pairPort: Int, udpPort: Int) -> String? {
        let list = store.remembered()
        guard let old = list.first(where: { $0.id == id }) else { return nil }
        let targetId = old.machineId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "wifi:\(ip):\(udpPort)"
            : old.id
        if targetId != id, list.contains(where: { $0.id == targetId }) {
            return nil
        }
        let existing = connections[id]
        let wasUp = existing?.hasSession ?? false
        tearDownBeforeAddressEdit(id: id, oldIp: old.ip, newIp: ip, existing: existing, wasUp: wasUp)
        guard let updated = store.updateAddress(id: id, ip: ip, httpPort: httpPort, pairPort: pairPort, udpPort: udpPort) else {
            return nil
        }
        let newId = updated.id
        refreshRemembered()
        discoveredServers.removeAll { $0.id == id || $0.id == newId }
        let server = updated.toDiscovered()
        if newId != id {
            migrateRememberedConnection(from: id, to: newId, server: server, existing: existing, wasUp: wasUp)
        } else {
            existing?.updateServer(server)
            if wasUp {
                connect(to: server, intent: .userInitiated)
            }
        }
        onPoolChanged?()
        return newId
    }

    private func tearDownBeforeAddressEdit(
        id: String,
        oldIp: String,
        newIp: String,
        existing: WifiConnection?,
        wasUp: Bool
    ) {
        if wasUp, oldIp == newIp {
            disconnect(id: id)
            return
        }
        cancelConnectTask(id)
        dropPairing(id)
        if wasUp, let existing {
            if existing.hasLiveSession {
                store.markSeen(id, at: now())
            }
            existing.markDisconnected()
        }
        clearRetry(id)
    }

    private func migrateRememberedConnection(
        from oldId: String,
        to newId: String,
        server: DiscoveredServer,
        existing: WifiConnection?,
        wasUp: Bool
    ) {
        if staleSatelliteIds.remove(oldId) != nil {
            staleSatelliteIds.insert(newId)
        }
        if let catalog = catalogs.removeValue(forKey: oldId) {
            catalogs[newId] = catalog
        }
        if let caps = capabilities.removeValue(forKey: oldId) {
            capabilities[newId] = caps
        }
        motionStatus.migrateConnection(from: oldId, to: newId)
        screenGrants.migrate(from: oldId, to: newId)
        if let existing {
            connections.removeValue(forKey: oldId)
            let fresh = WifiConnection(id: newId, server: server, tickIntervalNs: tickIntervalNs)
            fresh.adoptMigratedState(from: existing)
            register(fresh)
            if wasUp {
                connect(to: server, intent: .userInitiated)
            }
        }
    }

    /// Forget self-unpairs on the satellite (`DELETE /api/pair`) before the
    /// key is dropped, using a read-only pin check so teardown never re-pins
    /// a forgotten host; then the row, key, pin, catalog and retry markers go.
    func forget(id: String) {
        let cached = knownServer(id)
        let teardown = captureForgetTeardown(id)
        cancelConnectTask(id)
        dropPairing(id)
        if let conn = connections[id] {
            if conn.hasLiveSession {
                store.markSeen(id, at: now())
            }
            conn.markDisconnected()
        }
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
        sendForgetTeardown(teardown)
    }

    struct ForgetTeardown {
        let endpoint: (ip: String, httpPort: Int)?
        let expectedPin: String?
        let proof: String
        let deviceId: String
        let connectionId: String?
        let pendingScreenStop: Task<Void, Never>?
    }

    func captureForgetTeardown(_ id: String) -> ForgetTeardown {
        let endpoint = rememberedEndpoint(id)
        let otherUsesIp = endpoint.map { ep in
            store.remembered().contains { $0.id != id && $0.ip == ep.ip }
                || connections.values.contains { $0.id != id && $0.server.ip == ep.ip }
        } ?? false
        if let ip = endpoint?.ip, !otherUsesIp {
            forgottenHosts.record(ip)
        }
        return ForgetTeardown(
            endpoint: endpoint,
            expectedPin: endpoint.flatMap { store.certPin(host: $0.ip) },
            proof: proofFor(id),
            deviceId: deviceId,
            connectionId: connections[id]?.connectionId,
            pendingScreenStop: pendingBackgroundStops.removeValue(forKey: id)
        )
    }

    func sendForgetTeardown(_ teardown: ForgetTeardown) {
        guard let endpoint = teardown.endpoint, !teardown.proof.isEmpty || teardown.connectionId != nil else { return }
        let expectedPin = teardown.expectedPin
        let verifier: PinVerifier = { _, der in
            guard let expectedPin else { return true }
            return sha256FingerprintHex(der) == expectedPin
        }
        let proof = teardown.proof
        let did = teardown.deviceId
        let connectionId = teardown.connectionId
        let pendingScreenStop = teardown.pendingScreenStop
        Task.detached(priority: .userInitiated) {
            await pendingScreenStop?.value
            let client = SatelliteControlHTTPClient(pinVerifier: verifier)
            if !proof.isEmpty {
                await client.unpair(ip: endpoint.ip, port: endpoint.httpPort, deviceId: did, hmacProof: proof)
            }
            if let connectionId {
                await client.deleteSession(
                    ip: endpoint.ip,
                    port: endpoint.httpPort,
                    connectionId: connectionId,
                    deviceId: did,
                    hmacProof: proof
                )
            }
        }
    }

    private func rememberedEndpoint(_ id: String) -> (ip: String, httpPort: Int)? {
        if let pooled = connections[id] {
            return (pooled.server.ip, pooled.server.httpPort)
        }
        if let cached = rememberedServer(id: id) {
            return (cached.ip, cached.httpPort)
        }
        return store.remembered().first { $0.id == id }.map { ($0.ip, $0.httpPort) }
    }
}
