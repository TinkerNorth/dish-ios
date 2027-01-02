// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation

/// Narrow pool bridge consumed by `SatelliteSessionCoordinator`.
@MainActor
protocol SatelliteSessionHost: AnyObject {
    func connection(for id: String) -> WifiConnection?
    func makeHooks(id: String) -> SessionHooks
    func refreshRemembered()
    func notePairingGap(_ gap: PairingGap, for id: String)
    func clearPairingGap(_ id: String)
    func clearRetry(_ id: String)
    func scheduleRetry(_ id: String)
    func handleTerminalAuth(_ id: String, loud: Bool)
    func emitFailure(_ id: String, _ intent: ConnectIntent, _ failure: ConnectionFailure)
    func notifyScreenGrantChanged(id: String, granted: Bool, denyReason: String?)
}

/// Owns Satellite declarative session opening (`PUT /api/connections`),
/// protocol version negotiation, catalog & capabilities probing, proactive
/// re-keying, enriched-ack drift reconciliation, and diagnostics snapshots.
@MainActor
final class SatelliteSessionCoordinator {
    var catalogs: [String: CatalogDTO] = [:]
    var capabilities: [String: ServerCapabilitiesDTO] = [:]
    var snapshotTimeoutSeconds = HostSnapshotPolicy.timeoutSeconds

    private let auth: SatelliteAuthContext
    private let screenGrants: ScreenGrantStore
    private let slotSync: SatelliteSlotSyncCoordinator
    private let now: @MainActor () -> Date
    private var rekeyInFlightClient: [String: ObjectIdentifier] = [:]
    private var rekeyPending: Set<String> = []
    weak var host: (any SatelliteSessionHost)?

    init(
        auth: SatelliteAuthContext,
        screenGrants: ScreenGrantStore,
        slotSync: SatelliteSlotSyncCoordinator,
        now: @escaping @MainActor () -> Date
    ) {
        self.auth = auth
        self.screenGrants = screenGrants
        self.slotSync = slotSync
        self.now = now
    }

    struct OpenedSession {
        let grant: WifiConnectionManager.SessionGrant
        let response: SessionResponse
        let sent: SatelliteSlotTable
        let revision: UInt64
    }

    func openSession(conn: WifiConnection, server: DiscoveredServer, intent: ConnectIntent) async {
        let id = WifiConnection.idFor(server)
        guard let pairingKey = auth.pairingKeyData(for: id) else {
            conn.markDisconnected()
            if intent != .userInitiated {
                host?.notePairingGap(.noKey(answered: false), for: id)
            }
            host?.emitFailure(id, intent, .noSharedKey)
            return
        }
        let revision = conn.sessionRevision
        if catalogs[id] == nil {
            await fetchCatalog(id: id, server: server)
        }
        guard isOpening(conn, revision: revision) else { return }
        if capabilities[id] == nil {
            await fetchCapabilities(id: id, server: server)
        }
        guard isOpening(conn, revision: revision) else { return }
        refreshControllerTypes(conn, id: id)
        let sent = conn.slotTable
        let offered = conn.offeredProtocolVersion
        let wantsScreen = capabilities[id]?.host.screen.supported == true
        let resp = await putSession(
            server: server,
            pairingKey: pairingKey,
            controllers: sent.descriptors,
            protocolVersion: offered,
            mouseControl: conn.wantsMouseControl,
            requestScreen: wantsScreen
        )
        guard isOpening(conn, revision: revision) else { return }
        switch WifiConnectionManager.classifyOpen(resp) {
        case .unauthorized:
            host?.handleTerminalAuth(id, loud: intent == .userInitiated)
        case let .versionMismatch(supported, supportedMin):
            if lowerOfferOrFail(conn, intent: intent, offered: offered, supported: supported, supportedMin: supportedMin) {
                await openSession(conn: conn, server: server, intent: intent)
            }
        case .refused:
            failRefusedOpen(conn, server: server, id: id, intent: intent, response: resp)
        case let .granted(grant):
            let opened = OpenedSession(grant: grant, response: resp, sent: sent, revision: revision)
            await adoptGrant(opened, conn: conn, server: server, pairingKey: pairingKey, intent: intent)
        }
    }

    func settleOffer(_ conn: WifiConnection, offered: Int, supported: Int, supportedMin: Int) -> WifiConnectionManager.OfferStep {
        let outcome = settleRejected(supported: supported, supportedMin: supportedMin)
        if outcome.verdict == .retryLower, outcome.settledVersion < offered {
            if outcome.settledVersion < conn.offeredProtocolVersion {
                conn.setOfferedProtocolVersion(outcome.settledVersion)
            }
            return .retryLower
        }
        conn.setProtocolCompat(compatForOutcome(outcome))
        conn.markDisconnected()
        return .failed(WifiConnectionManager.versionFailure(for: outcome.verdict))
    }

    func lowerOfferOrFail(_ conn: WifiConnection, intent: ConnectIntent, offered: Int, supported: Int, supportedMin: Int) -> Bool {
        switch settleOffer(conn, offered: offered, supported: supported, supportedMin: supportedMin) {
        case .retryLower:
            return true
        case let .failed(failure):
            host?.emitFailure(conn.id, intent, failure)
            return false
        }
    }

    func applyScreenGrant(_ grant: HostFeatureGrant, to conn: WifiConnection, serverId: String) {
        conn.screenGranted = grant.granted
        conn.screenDenyReason = grant.granted ? nil : grant.reason
        if grant.granted || screenGrants.showsPlayCard(for: serverId) {
            screenGrants.recordGrant(grant.granted, for: serverId)
        }
    }

    func refreshControllerTypes(_ conn: WifiConnection, id: String) {
        let catalog = catalogs[id]
        conn.editSlots { table in
            for (slotId, slot) in table.slots {
                let type = preferredControllerType(in: catalog, for: slot.emulateAs)
                table.setControllerType(type, for: slotId)
                table.setTypeOffersDs4(typeOffersDs4Touchpad(in: catalog, type: type), for: slotId)
            }
        }
    }

    func fetchCatalog(id: String, server: DiscoveredServer) async {
        guard let conn = host?.connection(for: id) else { return }
        let revision = conn.sessionRevision
        let catalog = await auth.http.getCatalog(ip: server.ip, port: server.httpPort)
        guard isOpening(conn, revision: revision) else { return }
        cacheCatalog(catalog, for: id)
    }

    func cacheCatalog(_ catalog: CatalogDTO, for id: String) {
        guard !catalog.controllerTypes.isEmpty else { return }
        catalogs[id] = catalog
    }

    func resolveControllerType(for id: String, emulateAs pad: EmulatedPad) -> Int {
        preferredControllerType(in: catalogs[id], for: pad)
    }

    func fetchCapabilities(id: String, server: DiscoveredServer) async {
        guard let conn = host?.connection(for: id), conn.hasSession else { return }
        let revision = conn.sessionRevision
        let probe = await auth.http.getCapabilities(ip: server.ip, port: server.httpPort)
        guard !Task.isCancelled, host?.connection(for: id) === conn, revision == conn.sessionRevision else { return }
        cacheCapabilities(probe, for: id)
    }

    func cacheCapabilities(_ probe: ServerCapabilitiesDTO, for id: String) {
        guard probe.reachable else { return }
        capabilities[id] = probe
        guard let conn = host?.connection(for: id) else { return }
        conn.setProbedBackendAvailable(probe.backendAvailable)
        conn.setMaxControllers(probe.maxControllers)
        let mouse = probe.host.mouseControl
        conn.setHostMouseControl(mouse.supported && mouse.available)
        conn.hostScreenPresent = probe.host.screenPresent
        conn.hostScreenSupported = probe.host.screen.supported
        conn.hostSoundSupported = probe.host.sound.supported
        conn.hostScreenCapabilities = probe.host.screen
        conn.hostSoundCapabilities = probe.host.sound
        if !probe.host.screenPresent || !probe.host.screen.supported, screenGrants.showsPlayCard(for: id) {
            screenGrants.recordGrant(false, for: id)
        }
        if !mouse.supported {
            conn.mouseControlDenyReason = ProtocolConstants.hostDenyNotSupported
        } else if !mouse.available {
            conn.mouseControlDenyReason = ProtocolConstants.hostDenyDisabledByHost
        } else if conn.mouseControlDenyReason == ProtocolConstants.hostDenyNotSupported
            || conn.mouseControlDenyReason == ProtocolConstants.hostDenyDisabledByHost
        {
            conn.mouseControlDenyReason = nil
        }
    }

    func migrateMetadata(from oldId: String, to newId: String) {
        if let catalog = catalogs.removeValue(forKey: oldId) {
            catalogs[newId] = catalog
        }
        if let caps = capabilities.removeValue(forKey: oldId) {
            capabilities[newId] = caps
        }
    }

    func forgetMetadata(for id: String) {
        catalogs.removeValue(forKey: id)
        capabilities.removeValue(forKey: id)
        rekeyInFlightClient.removeValue(forKey: id)
        rekeyPending.remove(id)
    }

    func capabilitiesFacts(_ id: String) -> SatelliteCapabilitiesFacts? {
        capabilities[id]?.facts(catalogVersion: catalogs[id].map(\.catalogVersion))
    }

    func connectionDiagnostics(_ id: String) async -> SnapshotReply? {
        guard let conn = host?.connection(for: id), conn.hasLiveSession, let connectionId = conn.connectionId else { return nil }
        return await auth.http.getConnectionDiagnostics(
            ip: conn.server.ip,
            port: conn.server.httpPort,
            connectionId: connectionId,
            deviceId: auth.deviceId,
            hmacProof: auth.proofFor(id),
            timeout: snapshotTimeoutSeconds
        )
    }
}

extension SatelliteSessionCoordinator {

    /// Serializes concurrent re-key requests for one live client so overlapping
    /// `PUT /api/connections` calls never rotate the token ahead of a dropped reply.
    func rekeySession(_ conn: WifiConnection) async {
        guard conn.hasLiveSession, let client = conn.client else { return }
        let id = conn.id
        let clientId = ObjectIdentifier(client)
        guard rekeyInFlightClient[id] != clientId else {
            rekeyPending.insert(id)
            return
        }
        rekeyInFlightClient[id] = clientId
        let sent = conn.slotTable
        let sentMouse = conn.wantsMouseControl
        await performRekey(conn, client: client, sent: sent, mouseControl: sentMouse)
        if rekeyInFlightClient[id] == clientId {
            rekeyInFlightClient.removeValue(forKey: id)
        }
        let followUp = rekeyPending.remove(id) != nil
        if followUp, conn.hasLiveSession, conn.client === client, conn.slotTable != sent || conn.wantsMouseControl != sentMouse {
            await rekeySession(conn)
        }
    }

    private func performRekey(_ conn: WifiConnection, client: SatelliteClient, sent: SatelliteSlotTable, mouseControl: Bool) async {
        let id = conn.id
        let server = conn.server
        guard let pairingKey = auth.pairingKeyData(for: id) else { return }
        let revision = conn.sessionRevision
        let wantsScreen = capabilities[id]?.host.screen.supported == true
        let resp = await putSession(
            server: server,
            pairingKey: pairingKey,
            controllers: sent.descriptors,
            protocolVersion: conn.offeredProtocolVersion,
            mouseControl: mouseControl,
            requestScreen: wantsScreen
        )
        guard conn.sessionRevision == revision, conn.client === client else { return }
        if resp.unauthorized || resp.verdict == .unauthorized {
            host?.handleTerminalAuth(id, loud: false)
            return
        }
        await applyRekey(resp, conn: conn, client: client, server: server, pairingKey: pairingKey, revision: revision, sent: sent)
    }

    func runReconcile(_ conn: WifiConnection) async {
        guard conn.hasLiveSession, let connectionId = conn.connectionId else {
            conn.setReconcileInFlight(false)
            return
        }
        let server = conn.server
        let revision = conn.sessionRevision
        let view = await auth.http.getSession(
            ip: server.ip,
            port: server.httpPort,
            connectionId: connectionId,
            deviceId: auth.deviceId,
            hmacProof: auth.proofFor(conn.id)
        )
        guard conn.sessionRevision == revision else { return }
        conn.setReconcileInFlight(false)
        if view.unauthorized || view.verdict == .unauthorized {
            host?.handleTerminalAuth(conn.id, loud: false)
            return
        }
        guard view.reachable, conn.hasLiveSession else { return }
        await converge(conn, to: view, server: server)
    }

    private func isOpening(_ conn: WifiConnection, revision: UInt64) -> Bool {
        !Task.isCancelled && conn.state == .linking && conn.sessionRevision == revision && host?.connection(for: conn.id) === conn
    }

    private func putSession(
        server: DiscoveredServer,
        pairingKey: Data,
        controllers: [ControllerDescriptor],
        protocolVersion: Int,
        mouseControl: Bool,
        requestScreen: Bool
    ) async -> SessionResponse {
        let proof = SessionCrypto.hmacProofHex(pairingKey: pairingKey, deviceId: auth.deviceId)
        return await auth.http.putSession(
            ip: server.ip,
            port: server.httpPort,
            deviceId: auth.deviceId,
            deviceName: auth.deviceName(),
            hmacProof: proof,
            controllers: controllers,
            protocolVersion: protocolVersion,
            mouseControl: mouseControl,
            requestScreen: requestScreen
        )
    }

    private func failRefusedOpen(
        _ conn: WifiConnection,
        server: DiscoveredServer,
        id: String,
        intent: ConnectIntent,
        response: SessionResponse
    ) {
        conn.markDisconnected()
        let identityChanged = auth.pinMismatches.consume(server.ip)
        let failure = refusedOpenFailure(
            identityChanged: identityChanged,
            httpStatus: response.httpStatus,
            reachable: response.reachable,
            detail: response.error
        )
        host?.emitFailure(id, intent, failure)
        if intent != .userInitiated, !identityChanged {
            host?.scheduleRetry(id)
        }
    }

    private func adoptGrant(
        _ opened: OpenedSession,
        conn: WifiConnection,
        server: DiscoveredServer,
        pairingKey: Data,
        intent: ConnectIntent
    ) async {
        let id = conn.id
        let grant = opened.grant
        guard let material = WifiConnectionManager.sessionMaterial(
            tokenHex: grant.tokenHex,
            saltHex: grant.saltHex,
            pairingKey: pairingKey
        ), let udpPort = UInt16(exactly: server.udpPort) else {
            conn.markDisconnected()
            host?.emitFailure(id, intent, .badSessionMaterial)
            return
        }
        let negotiated = settleAccepted(echoedVersion: opened.response.protocolVersion)
        let client = SatelliteClient()
        let aimed = await client.setConnectionParamsAsync(
            host: server.ip,
            udpPort: udpPort,
            token: material.token,
            sessionKey: material.key,
            protocolVersion: negotiated.settledVersion
        )
        guard isOpening(conn, revision: opened.revision) else {
            client.closeSocketAsync()
            return
        }
        guard aimed else {
            conn.markDisconnected()
            host?.emitFailure(id, intent, .sessionLinkFailed)
            if intent != .userInitiated {
                host?.scheduleRetry(id)
            }
            return
        }
        await refreshMetadataAndConnect(opened: opened, negotiated: negotiated, client: client, conn: conn, server: server)
    }

    private func refreshMetadataAndConnect(
        opened: OpenedSession,
        negotiated: ProtocolOutcome,
        client: SatelliteClient,
        conn: WifiConnection,
        server: DiscoveredServer
    ) async {
        let id = conn.id
        let response = opened.response
        conn.adoptProtocol(negotiated)
        conn.setMaxControllers(response.maxControllers)
        auth.store.remember(server)
        auth.store.markSeen(id, at: now())
        host?.refreshRemembered()
        host?.clearPairingGap(id)
        host?.clearRetry(id)
        conn.mouseControlGranted = response.mouseControl.granted
        conn.mouseControlDenyReason = response.mouseControl.granted ? nil : response.mouseControl.reason
        applyScreenGrant(response.screen, to: conn, serverId: id)
        await fetchCatalog(id: id, server: server)
        if isOpening(conn, revision: opened.revision) {
            await fetchCapabilities(id: id, server: server)
        }
        guard isOpening(conn, revision: opened.revision), let hooks = host?.makeHooks(id: id) else {
            client.closeSocketAsync()
            return
        }
        let changed = slotSync.recordSessionSlots(response.controllers, sent: opened.sent, on: conn)
        conn.markConnected(client: client, connectionId: opened.grant.connectionId, epoch: response.epoch, hooks: hooks)
        conn.convergeIndices(changed)
        host?.notifyScreenGrantChanged(id: id, granted: conn.screenGranted, denyReason: conn.screenDenyReason)
    }

    private func applyRekey(
        _ resp: SessionResponse,
        conn: WifiConnection,
        client: SatelliteClient,
        server: DiscoveredServer,
        pairingKey: Data,
        revision: UInt64,
        sent: SatelliteSlotTable
    ) async {
        guard case let .granted(grant) = WifiConnectionManager.classifyOpen(resp),
              let material = WifiConnectionManager.sessionMaterial(
                  tokenHex: grant.tokenHex,
                  saltHex: grant.saltHex,
                  pairingKey: pairingKey
              ),
              let udpPort = UInt16(exactly: server.udpPort),
              let target = await SendTarget.resolveAsync(host: server.ip, udpPort: udpPort),
              conn.hasLiveSession,
              conn.client === client,
              conn.sessionRevision == revision else { return }
        let negotiated = settleAccepted(echoedVersion: resp.protocolVersion)
        client.setConnectionParams(
            target: target,
            token: material.token,
            sessionKey: material.key,
            protocolVersion: negotiated.settledVersion
        )
        conn.mouseControlGranted = resp.mouseControl.granted
        conn.mouseControlDenyReason = resp.mouseControl.granted ? nil : resp.mouseControl.reason
        let previousScreen = (conn.screenGranted, conn.screenDenyReason)
        applyScreenGrant(resp.screen, to: conn, serverId: conn.id)
        if previousScreen.0 != conn.screenGranted || previousScreen.1 != conn.screenDenyReason {
            host?.notifyScreenGrantChanged(id: conn.id, granted: conn.screenGranted, denyReason: conn.screenDenyReason)
        }
        conn.setMaxControllers(resp.maxControllers)
        conn.adoptProtocol(negotiated)
        let registering = conn.adoptRenewal(epoch: resp.epoch)
        let changed = slotSync.recordSessionSlots(resp.controllers, sent: sent, on: conn, registering: registering)
        conn.convergeIndices(changed)
    }

    private func converge(_ conn: WifiConnection, to view: SessionViewDto, server: DiscoveredServer) async {
        let applied = view.controllers.map {
            AppliedSlot(
                ctrlIdx: UInt8(truncatingIfNeeded: $0.ctrlIdx),
                appliedType: UInt8(truncatingIfNeeded: $0.appliedType),
                active: $0.active
            )
        }
        if appliedMatchesDesired(desired: conn.desiredSlots(), applied: applied) {
            conn.setLastAppliedEpoch(view.epoch)
            let previousScreen = (conn.screenGranted, conn.screenDenyReason)
            applyScreenGrant(view.screen, to: conn, serverId: conn.id)
            if previousScreen.0 != conn.screenGranted || previousScreen.1 != conn.screenDenyReason {
                host?.notifyScreenGrantChanged(id: conn.id, granted: conn.screenGranted, denyReason: conn.screenDenyReason)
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
}
