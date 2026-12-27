// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation

extension WifiConnectionManager {

    /// The session PUT's grant, decoded as far as the control plane needs:
    /// the connection id and the HKDF inputs.
    struct SessionGrant: Equatable {
        let connectionId: String
        let tokenHex: String
        let saltHex: String
    }

    /// How a session PUT response is acted on.
    enum OpenOutcome: Equatable {
        case unauthorized
        /// 409 with the satellite's range (0 for a bound the body lacked).
        case versionMismatch(supported: Int, supportedMin: Int)
        case refused
        case granted(SessionGrant)
    }

    /// Classify a session PUT response. The terminal 401 and the 409 come
    /// first; a reachable reply with the three grant fields is a grant;
    /// anything else is a refusal.
    nonisolated static func classifyOpen(_ resp: SessionResponse) -> OpenOutcome {
        let unauthorized = resp.unauthorized || resp.verdict == .unauthorized
        if unauthorized {
            return .unauthorized
        }
        if resp.verdict == .versionMismatch {
            return .versionMismatch(supported: resp.supportedProtocol, supportedMin: resp.supportedProtocolMin)
        }
        guard resp.reachable,
              let connectionId = resp.connectionId,
              let tokenHex = resp.token,
              let saltHex = resp.sessionSalt else { return .refused }
        return .granted(SessionGrant(connectionId: connectionId, tokenHex: tokenHex, saltHex: saltHex))
    }

    /// Derive the session key from a grant's token and salt hex:
    /// `HKDF-SHA256(pairingKey, sessionSalt, "satellite-session-v1" || token)`.
    /// Nil on malformed hex, which no retry can fix.
    nonisolated static func sessionMaterial(
        tokenHex: String,
        saltHex: String,
        pairingKey: Data
    ) -> (token: UInt32, key: SymmetricKey)? {
        guard let tokenData = hexToBytes(tokenHex), tokenData.count == 4,
              let saltData = hexToBytes(saltHex),
              saltData.count == ProtocolConstants.sessionSaltSize else { return nil }
        let token = tokenData.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let key = SessionCrypto.deriveSessionKey(pairingKey: pairingKey, salt: saltData, token: token)
        return (token, key)
    }

    // MARK: - Open

    /// Reconciliation can open a session outside the cancellable connect task.
    private func isOpening(_ conn: WifiConnection, revision: UInt64) -> Bool {
        !Task.isCancelled && conn.state == .linking && conn.sessionRevision == revision && get(conn.id) === conn
    }

    /// One declarative `PUT /api/connections` with the whole desired
    /// controller set, then the HKDF key handoff to a fresh UDP client. The
    /// pairing key never reaches the data plane.
    func openSession(conn: WifiConnection, server: DiscoveredServer, intent: ConnectIntent) async {
        let id = WifiConnection.idFor(server)
        guard let pairingKey = pairingKeyData(for: id) else {
            failOpenWithoutKey(conn, id: id, intent: intent)
            return
        }
        let revision = conn.sessionRevision
        await readCatalogIfUnread(id: id, server: server)
        guard isOpening(conn, revision: revision) else { return }
        await readCapabilitiesIfUnread(id: id, server: server)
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
        switch Self.classifyOpen(resp) {
        case .unauthorized:
            handleTerminalAuth(id, loud: intent == .userInitiated)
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

    /// `mouseControl` and `requestScreen` ask for host features; the grants
    /// come back in the response. `screen` is asked only while capabilities say
    /// `host.screen.supported` (contract §Session).
    private func putSession(
        server: DiscoveredServer,
        pairingKey: Data,
        controllers: [ControllerDescriptor],
        protocolVersion: Int,
        mouseControl: Bool,
        requestScreen: Bool
    ) async -> SessionResponse {
        let proof = SessionCrypto.hmacProofHex(pairingKey: pairingKey, deviceId: deviceId)
        return await http.putSession(
            ip: server.ip,
            port: server.httpPort,
            deviceId: deviceId,
            deviceName: deviceName(),
            hmacProof: proof,
            controllers: controllers,
            protocolVersion: protocolVersion,
            mouseControl: mouseControl,
            requestScreen: requestScreen
        )
    }

    // MARK: - Version negotiation (contract §Versioning)

    /// What a 409's range leaves of an attempt.
    enum OfferStep: Equatable {
        /// The lower offer now stored on the connection may go on.
        case retryLower
        /// The attempt is over and the row's chip says which end must update.
        case failed(ConnectionFailure)
    }

    /// Reads a 409's range against the offer this request actually sent.
    /// Comparing against `offered` (rather than the shared `conn.offeredProtocolVersion`)
    /// keeps concurrent Path A + Path B pairing against a v4 Satellite from falsely
    /// failing when the sibling request lowers the offer first, while still failing
    /// if a server repeats a range it already rejected.
    func settleOffer(_ conn: WifiConnection, offered: Int, supported: Int, supportedMin: Int) -> OfferStep {
        let outcome = settleRejected(supported: supported, supportedMin: supportedMin)
        if outcome.verdict == .retryLower, outcome.settledVersion < offered {
            if outcome.settledVersion < conn.offeredProtocolVersion {
                conn.setOfferedProtocolVersion(outcome.settledVersion)
            }
            return .retryLower
        }
        conn.setProtocolCompat(compatForOutcome(outcome))
        conn.markDisconnected()
        return .failed(Self.versionFailure(for: outcome.verdict))
    }

    /// True when the attempt may go on with the lower offer; false when it
    /// is over and the failure is reported.
    func lowerOfferOrFail(_ conn: WifiConnection, intent: ConnectIntent, offered: Int, supported: Int, supportedMin: Int) -> Bool {
        switch settleOffer(conn, offered: offered, supported: supported, supportedMin: supportedMin) {
        case .retryLower:
            return true
        case let .failed(failure):
            emitFailure(conn.id, intent, failure)
            return false
        }
    }

    /// The failure a 409 surfaces once the attempt is over.
    nonisolated static func versionFailure(for verdict: ProtocolVerdict) -> ConnectionFailure {
        switch verdict {
        case .updateDish: .dishUpdateRequired
        case .updateSatellite: .satelliteUpdateRequired
        case .unusable, .retryLower, .settled: .protocolMismatch
        }
    }

    /// No usable key on disk: only a fresh user-initiated pair helps, so a
    /// silent attempt parks the row on "Needs pairing".
    private func failOpenWithoutKey(_ conn: WifiConnection, id: String, intent: ConnectIntent) {
        conn.markDisconnected()
        if intent != .userInitiated {
            markStale(id)
        }
        emitFailure(id, intent, .noSharedKey)
    }

    /// Down, moved, refused or malformed. A TOFU mismatch aborted the
    /// handshake before any bytes flowed and is an identity problem no retry
    /// can outrun; any other failure on a silent attempt re-enters the
    /// backoff curve.
    private func failRefusedOpen(
        _ conn: WifiConnection,
        server: DiscoveredServer,
        id: String,
        intent: ConnectIntent,
        response: SessionResponse
    ) {
        conn.markDisconnected()
        let identityChanged = pinMismatches.consume(server.ip)
        emitFailure(
            id,
            intent,
            refusedOpenFailure(
                identityChanged: identityChanged,
                httpStatus: response.httpStatus,
                reachable: response.reachable,
                detail: response.error
            )
        )
        if intent != .userInitiated, !identityChanged {
            scheduleRetry(id)
        }
    }

    /// A granted PUT and the descriptors it carried.
    struct OpenedSession {
        let grant: SessionGrant
        let response: SessionResponse
        let sent: SatelliteSlotTable
        let revision: UInt64
    }

    /// Derive the key, aim the socket, record the applied slots and go live.
    private func adoptGrant(
        _ opened: OpenedSession,
        conn: WifiConnection,
        server: DiscoveredServer,
        pairingKey: Data,
        intent: ConnectIntent
    ) async {
        let id = conn.id
        let grant = opened.grant
        let response = opened.response
        guard let material = Self.sessionMaterial(tokenHex: grant.tokenHex, saltHex: grant.saltHex, pairingKey: pairingKey),
              let udpPort = UInt16(exactly: server.udpPort) else
        {
            conn.markDisconnected()
            emitFailure(id, intent, .badSessionMaterial)
            return
        }
        // The SETTLED version, never the offer: a pre-versioning satellite
        // echoes 1 whatever was asked, and the 0x000C shape follows the echo.
        let negotiated = settleAccepted(echoedVersion: response.protocolVersion)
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
            emitFailure(id, intent, .sessionLinkFailed)
            if intent != .userInitiated {
                scheduleRetry(id)
            }
            return
        }
        await refreshMetadataAndConnect(
            opened: opened,
            negotiated: negotiated,
            client: client,
            conn: conn,
            server: server
        )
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
        store.remember(server)
        store.markSeen(id, at: now())
        refreshRemembered()
        clearStale(id)
        clearRetry(id)
        conn.mouseControlGranted = response.mouseControl.granted
        conn.mouseControlDenyReason = response.mouseControl.granted ? nil : response.mouseControl.reason
        applyScreenGrant(response.screen, to: conn, serverId: id)
        await fetchCatalog(id: id, server: server)
        if isOpening(conn, revision: opened.revision) {
            await fetchCapabilities(id: id, server: server)
        }
        guard isOpening(conn, revision: opened.revision) else {
            client.closeSocketAsync()
            return
        }
        let changed = recordSessionSlots(response.controllers, sent: opened.sent, on: conn)
        conn.markConnected(client: client, connectionId: opened.grant.connectionId, epoch: response.epoch, hooks: makeHooks(id: id))
        conn.convergeIndices(changed)
        onScreenGrantChanged?(id, conn.screenGranted, conn.screenDenyReason)
    }

    /// Records the session's `hostFeatures.screen` verdict on `conn` and in the
    /// persisted grant store when the PC supports screen streaming.
    func applyScreenGrant(_ grant: HostFeatureGrant, to conn: WifiConnection, serverId: String) {
        conn.screenGranted = grant.granted
        conn.screenDenyReason = grant.granted ? nil : grant.reason
        if grant.granted || screenGrants.showsPlayCard(for: serverId) {
            screenGrants.recordGrant(grant.granted, for: serverId)
        }
    }

    /// Each descriptor's type is resolved as a PUT is built, against the
    /// newest catalog and the pad's pick, so a first contact already
    /// emulates every pad as itself: the type, and the catalog's word on
    /// that type's touchpad, which the descriptor's mode reads.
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

    /// The probe is unauthenticated, so a satellite never probed is asked
    /// once before the first PUT.
    private func readCapabilitiesIfUnread(id: String, server: DiscoveredServer) async {
        guard capabilities[id] == nil else { return }
        await fetchCapabilities(id: id, server: server)
    }

    /// The catalog is unauthenticated, so a satellite never seen before is
    /// asked once before the first PUT; the refresh after the grant keeps it
    /// current for the sessions that follow.
    private func readCatalogIfUnread(id: String, server: DiscoveredServer) async {
        guard catalogs[id] == nil else { return }
        await fetchCatalog(id: id, server: server)
    }

    func reportSlotNotApplied(_ slotId: String, on id: String) {
        emit(.failure(serverId: id, .controllerNotApplied, attempt: .own))
        onSlotRegistrationFailed?(slotId)
    }

    // MARK: - Catalog

    /// Best-effort: an empty catalog (unreachable or pre-catalog satellite) is
    /// not cached, so a bound pad stays on the legacy type.
    func fetchCatalog(id: String, server: DiscoveredServer) async {
        guard let conn = get(id) else { return }
        let revision = conn.sessionRevision
        let catalog = await http.getCatalog(ip: server.ip, port: server.httpPort)
        guard isOpening(conn, revision: revision) else { return }
        cacheCatalog(catalog, for: id)
    }

    func cacheCatalog(_ catalog: CatalogDTO, for id: String) {
        guard !catalog.controllerTypes.isEmpty else { return }
        catalogs[id] = catalog
    }

    /// The type a bound pad is emulated as: its pick through the catalog.
    func resolveControllerType(for id: String, emulateAs pad: EmulatedPad) -> Int {
        preferredControllerType(in: catalogs[id], for: pad)
    }

    // MARK: - Capabilities probe

    /// Best-effort, like the catalog: an unreachable or pre-probe satellite
    /// leaves no entry.
    func fetchCapabilities(id: String, server: DiscoveredServer) async {
        guard let conn = get(id), conn.hasSession else { return }
        let revision = conn.sessionRevision
        let probe = await http.getCapabilities(ip: server.ip, port: server.httpPort)
        guard !Task.isCancelled, get(id) === conn, revision == conn.sessionRevision else { return }
        cacheCapabilities(probe, for: id)
    }

    /// The probe's word on capacity and mouse control reaches the slots.
    func cacheCapabilities(_ probe: ServerCapabilitiesDTO, for id: String) {
        guard probe.reachable else { return }
        capabilities[id] = probe
        guard let conn = get(id) else { return }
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

    // MARK: - Proactive re-key

    /// Re-PUT before the send counter can exhaust: the token, salt and key
    /// rotate and the counters restart on the same socket, so the hot path
    /// never blips. Failures stay silent; death and terminal-auth paths
    /// already report a satellite that is gone.
    func rekeySession(_ conn: WifiConnection) async {
        guard conn.hasLiveSession, let client = conn.client else { return }
        let id = conn.id
        let server = conn.server
        guard let pairingKey = pairingKeyData(for: id) else { return }
        let revision = conn.sessionRevision
        let sent = conn.slotTable
        let wantsScreen = capabilities[id]?.host.screen.supported == true
        let resp = await putSession(
            server: server,
            pairingKey: pairingKey,
            controllers: sent.descriptors,
            protocolVersion: conn.offeredProtocolVersion,
            mouseControl: conn.wantsMouseControl,
            requestScreen: wantsScreen
        )
        guard conn.sessionRevision == revision, conn.client === client else { return }
        if resp.unauthorized || resp.verdict == .unauthorized {
            handleTerminalAuth(id, loud: false)
            return
        }
        await applyRekey(resp, conn: conn, client: client, server: server, pairingKey: pairingKey, revision: revision, sent: sent)
    }

    /// A death and reconnect during the PUT's flight replaced the session;
    /// stale material must not re-arm the dead client.
    private func applyRekey(
        _ resp: SessionResponse,
        conn: WifiConnection,
        client: SatelliteClient,
        server: DiscoveredServer,
        pairingKey: Data,
        revision: UInt64,
        sent: SatelliteSlotTable
    ) async {
        guard case let .granted(grant) = Self.classifyOpen(resp),
              let material = Self.sessionMaterial(tokenHex: grant.tokenHex, saltHex: grant.saltHex, pairingKey: pairingKey),
              let udpPort = UInt16(exactly: server.udpPort),
              let target = await SendTarget.resolveAsync(host: server.ip, udpPort: udpPort) else { return }
        let sameSession = conn.hasLiveSession && conn.client === client
        guard sameSession, conn.sessionRevision == revision else { return }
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
            onScreenGrantChanged?(conn.id, conn.screenGranted, conn.screenDenyReason)
        }
        conn.setMaxControllers(resp.maxControllers)
        conn.adoptProtocol(negotiated)
        let registering = conn.adoptRenewal(epoch: resp.epoch)
        let changed = recordSessionSlots(resp.controllers, sent: sent, on: conn, registering: registering)
        conn.convergeIndices(changed)
    }
}

/// What a PUT that did not grant means: an identity that changed, HTTP 503
/// busy, a PC that gave no HTTPS answer at all, or one that answered and refused.
func refusedOpenFailure(identityChanged: Bool, httpStatus: Int = 0, reachable: Bool, detail: String?) -> ConnectionFailure {
    if identityChanged {
        return .identityChanged
    }
    if httpStatus == 503 {
        return .serverBusy
    }
    guard reachable else { return .unreachable(detail: detail ?? "") }
    return .sessionRefused(detail: detail)
}
