// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// The Connections tab's facts and intents: the paired and found PCs from
/// the pool, each with where it stands and why the person's last attempt
/// on it failed, a scan, a connect, a reconnect, a graceful disconnect, a
/// Forget that self-unpairs, and a PC added by its address.
package extension AppModel {

    /// The pool's signals reach the model: an event is kept for the pages and
    /// a satellite that wants a PIN opens its card; a refused slot lets its
    /// binding go; a client or pool change moves the pads' routes; and the
    /// remembered satellites are reached for at once.
    internal func wireNetwork() {
        let wifi = network.wifi
        wifi.onEvent = { [weak self] event in self?.connectionEvent(event) }
        wifi.onSlotRegistrationFailed = { [weak self] slotId in self?.slotRefused(slotId) }
        wifi.onSlotApplied = { [weak self] connectionId, slotId in self?.slotConfirmed(connectionId: connectionId, slotId: slotId) }
        wifi.onClientChanged = { [weak self] in self?.clientChanged() }
        wifi.onPoolChanged = { [weak self] in self?.wifiPoolChanged() }
        followAttachedPads()
        if onboarding.state.localNetworkPrimed {
            wifi.autoReconnectAll()
        }
    }

    private func wifiPoolChanged() {
        refreshRouting()
        syncContinuousDiscovery()
    }

    /// Every remembered satellite and paired Moonlight host, in name order.
    internal var pairedFacts: [ConnectionFact] {
        let rememberedWifi = Set(network.wifi.remembered().map(\.id))
        let rememberedMoonlight = Set(network.moonlight.rememberedHosts.filter(\.paired).map(\.id))
        let allowed = rememberedWifi.union(rememberedMoonlight)
        return network.hub.connections.filter { allowed.contains($0.id) }.map(pairedFact)
    }

    /// What discovery heard that is not paired (both Satellite and Moonlight),
    /// plus PCs typed by address that the pool holds.
    internal var foundFacts: [ConnectionFact] {
        let remembered = Set(network.wifi.remembered().map(\.id))
        let heard = network.wifi.discoveredServers
        let heardIds = Set(heard.map(\.id))
        let typed = network.wifi.connections.values.map(\.server)
            .filter { $0.source == .manual && !heardIds.contains($0.id) }
            .sorted { $0.id < $1.id }
        let satelliteRows = (heard + typed).filter { !remembered.contains($0.id) }.map(foundFact)

        let pairedMoonlight = Set(network.moonlight.rememberedHosts.filter(\.paired).map(\.id))
        let heardMoonlight = network.moonlight.discoveredHosts
        let heardMoonlightIds = Set(heardMoonlight.map(\.id))
        let manualMoonlight = network.moonlight.rememberedHosts
            .filter { !$0.paired && !heardMoonlightIds.contains($0.id) }
            .map(\.host)
        let moonlightRows = (heardMoonlight + manualMoonlight)
            .filter { !pairedMoonlight.contains($0.id) }
            .map(foundMoonlightFact)

        return (satelliteRows + moonlightRows).sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            if $0.kind != $1.kind {
                return $0.kind == .satellite
            }
            return $0.id < $1.id
        }
    }

    private func foundFact(_ server: DiscoveredServer) -> ConnectionFact {
        let live = poolLive(server.id)
        return ConnectionFact(
            id: server.id,
            name: server.name,
            address: server.ip,
            kind: .satellite,
            state: foundState(live),
            notice: attemptNotice(attemptNotices.state[server.id], live: live)
        )
    }

    private func foundMoonlightFact(_ host: MoonlightHost) -> ConnectionFact {
        ConnectionFact(
            id: host.id,
            name: host.name.isEmpty ? host.address : host.name,
            address: host.address,
            kind: .moonlight,
            state: .needsPairing,
            notice: nil
        )
    }

    /// A found PC is being reached for while the pool reaches it, else it
    /// waits for a PIN.
    private func foundState(_ live: LinkState) -> ConnectionState {
        switch live {
        case .connecting: .connecting
        case .connected, .unstable, .stale, .saved, .ready: .needsPairing
        }
    }

    /// Where the pool's entry for a PC stands; one it never reached for rests.
    private func poolLive(_ id: String) -> LinkState {
        network.hub.summary(id)?.live ?? .saved
    }

    private func pairedFact(_ row: ConnectionSummary) -> ConnectionFact {
        let probe = network.wifi.capabilities[row.id]
        let conn = network.wifi.get(row.id)
        let mouseGranted = conn?.mouseControlGranted ?? false || (conn?.hostMouseControl ?? false)
        let moonlightPhase = row.kind == .moonlight ? network.moonlight.connections[row.id]?.phase : nil
        let takenOver = switch moonlightPhase {
        case .failed(.dropped): true
        default: false
        }
        return ConnectionFact(
            id: row.id,
            name: row.name,
            address: row.address,
            kind: row.kind,
            state: connectionState(row),
            notice: attemptNotice(attemptNotices.state[row.id], live: row.live),
            boundControllerIds: row.boundSlotIds,
            satelliteVersion: probe.flatMap(satelliteVersion),
            protocolVersion: sessionProtocolVersion(row),
            features: probe.map {
                SatelliteFeaturesFact(
                    motion: $0.motionAvailable,
                    rumble: $0.host.rumble.available,
                    hapticAudio: $0.controllerAudio.hapticAudio
                )
            },
            maxControllers: row.maxControllers,
            otherSlots: row.otherSlots,
            mouseControlGranted: mouseGranted,
            mouseControlDenyReason: conn?.mouseControlDenyReason,
            protocolCompat: row.compat,
            retryingInSeconds: network.wifi.retryRemainingSeconds(for: row.id),
            backendName: probe?.backendRows.first(where: { $0.available == true })?.id,
            takenOver: takenOver
        )
    }

    /// The version a live session speaks; nil while none is up.
    private func sessionProtocolVersion(_ row: ConnectionSummary) -> Int? {
        guard sessionIsUp(row.live) else { return nil }
        return network.wifi.get(row.id)?.settledProtocolVersion
    }

    private func connectionState(_ row: ConnectionSummary) -> ConnectionState {
        switch row.live {
        case .connected: .online(latencyMs: wholeMilliseconds(row.latencyMs), controllers: row.boundSlotIds.count)
        case .unstable: .unsteady(latencyMs: wholeMilliseconds(row.latencyMs), controllers: row.boundSlotIds.count)
        case .connecting: .connecting
        case .stale: .needsPairing
        case .saved, .ready: .offline(lastSeen: network.wifi.store.lastSeen(row.id))
        }
    }

    /// The PC typed by its address: whether the pool reaches for it now, and
    /// what the attempt left.
    internal var addedByAddressFact: AddedByAddressFact? {
        guard let server = addedByAddress else { return nil }
        let live = poolLive(server.id)
        return AddedByAddressFact(
            id: server.id,
            reaching: live == .connecting,
            failure: attemptNotice(attemptNotices.state[server.id], live: live),
            completed: customSatelliteCompleted
        )
    }

    internal var addedMoonlightByAddressFact: AddedMoonlightByAddressFact? {
        guard let address = customMoonlightAddress else { return nil }
        return AddedMoonlightByAddressFact(
            address: address,
            connecting: addingCustomMoonlight,
            notAnswered: customMoonlightErrorAddress == address,
            completed: customMoonlightCompleted
        )
    }

    // MARK: - What an attempt leaves

    internal func recordNotice(_ failure: ConnectionFailure, for id: String) {
        attemptNotices.updateState { $0.merging([id: failure]) { _, latest in latest } }
    }

    internal func clearNotice(_ id: String) {
        attemptNotices.updateState { $0.filter { $0.key != id } }
    }

    /// A PC whose session is up with its acks flowing has nothing left to
    /// word; one that opened and hears nothing back keeps its word.
    internal func clearNoticesOfLiveRows() {
        for conn in network.wifi.connections.values where conn.hasLiveSession && conn.latencySamples > 0 {
            clearNotice(conn.id)
        }
    }

    /// The address sheet appearing: the last attempt's failure is not this one's.
    internal func clearAddedByAddressNotice() {
        customMoonlightErrorAddress = nil
        clearCustomConnectionCompletion()
        guard let id = addedByAddress?.id else { return }
        clearNotice(id)
    }

    internal func clearCustomConnectionCompletion() {
        pendingCustomSatelliteId = nil
        customSatelliteCompleted = false
        customMoonlightCompleted = false
    }

    private func startReaching(_ id: String) {
        reaching.updateState { $0.union([id]) }
    }

    private func stopReaching(_ id: String) {
        reaching.updateState { $0.subtracting([id]) }
    }

    /// The links are followed as they settle: Observation says a connection's
    /// state or its first acks moved; the PCs reached for keep the ones still
    /// linking, and a PC whose acks flow drops its notice.
    internal func followReaching() {
        withObservationTracking {
            _ = network.wifi.connections.values.map { ($0.state, $0.latencySamples) }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.linksMoved() }
        }
    }

    private func linksMoved() {
        let pool = network.wifi.connections
        reaching.updateState { ids in ids.filter { pool[$0]?.state == .linking } }
        clearNoticesOfLiveRows()
        resolvePendingCustomSatellite()
        syncContinuousDiscovery()
        followReaching()
    }

    internal func resolvePendingCustomSatellite() {
        guard let pendingId = pendingCustomSatelliteId,
              let conn = network.wifi.get(pendingId),
              conn.state == .live else { return }
        pendingCustomSatelliteId = nil
        customSatelliteCompleted = true
    }

    // MARK: - Connection Intents

    /// Connect a paired or found satellite at its freshest known address; a
    /// satellite with no key answers with its pairing card. The attempt is
    /// the person's: its row reads connecting, the last attempt's failure
    /// goes, and a failure of this one is kept for the row.
    func connect(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            network.moonlight.retrySessions()
            return
        }
        guard let server = network.wifi.knownServer(id) else { return }
        clearNotice(id)
        dismissFailedApply(on: id)
        startReaching(id)
        network.wifi.connect(to: server)
    }

    /// A row's Reconnect: a session that stopped answering closes and opens
    /// again; one that is down is reached for.
    func reconnect(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            network.moonlight.retrySessions()
            return
        }
        if network.hub.summary(id)?.live == .unstable {
            network.wifi.disconnect(id: id)
        }
        connect(id)
    }

    /// Close the session the graceful way, or stop reaching for the PC; the
    /// row and the key stay.
    func disconnect(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            disconnectMoonlightHost(id)
            return
        }
        stopReaching(id)
        network.wifi.disconnect(id: id)
    }

    /// The satellite is told this iPhone unpaired itself, then every pad
    /// bound there lets go and the row, the key and the pin go.
    func forget(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            forgetMoonlightHost(id)
            return
        }
        stopReaching(id)
        clearNotice(id)
        network.hub.forgetBindings(of: id)
        network.wifi.forget(id: id)
        refreshRouting()
    }

    /// A PC typed by unified `host[:port]` (IPv4, DNS/mDNS, or bracketed IPv6)
    /// plus an optional custom UDP port (D-68). False when the text is invalid.
    @discardableResult
    func addByAddress(_ text: String, udpPort: String = "") -> Bool {
        guard let manual = DiscoveredServer.manual(from: text, udpPortText: udpPort) else { return false }
        let server = existingRememberedServer(matching: manual) ?? manual
        clearNotice(server.id)
        addedByAddress = server
        customSatelliteCompleted = false
        if network.wifi.get(server.id)?.state == .live {
            pendingCustomSatelliteId = nil
            stopReaching(server.id)
            network.wifi.connect(to: server)
            customSatelliteCompleted = true
            return true
        }
        pendingCustomSatelliteId = server.id
        startReaching(server.id)
        network.wifi.connect(to: server)
        return true
    }

    private func existingRememberedServer(matching manual: DiscoveredServer) -> DiscoveredServer? {
        if let pooled = network.wifi.connections.values.first(where: { conn in
            conn.server.ip == manual.ip
                && conn.server.httpPort == manual.httpPort
                && conn.server.udpPort == manual.udpPort
                && network.wifi.remembered().contains(where: { $0.id == conn.id })
        }) {
            return pooled.server
        }
        return network.wifi.remembered().first {
            $0.ip == manual.ip && $0.httpPort == manual.httpPort && $0.udpPort == manual.udpPort
        }?.toDiscovered()
    }

    /// Connects a Moonlight host by `host[:port]` from the unified `Custom connection`
    /// sheet. Probes `/serverinfo`; opens pairing when unpaired, dismisses when paired,
    /// or surfaces reach error.
    @discardableResult
    func connectCustomMoonlight(_ text: String) -> Bool {
        guard let address = moonlightAddress(from: text), case .valid = parseHostAddress(address) else { return false }
        customMoonlightAddress = address
        customMoonlightErrorAddress = nil
        customMoonlightCompleted = false
        addingCustomMoonlight = true
        let moonlight = network.moonlight
        Task { @MainActor [weak self] in
            let host = await moonlight.addManualHostOutcome(address)
            guard let self else { return }
            addingCustomMoonlight = false
            guard let host else {
                customMoonlightErrorAddress = address
                return
            }
            if network.moonlight.rememberedHosts.contains(where: { $0.id == host.id && $0.paired }) {
                customMoonlightCompleted = true
            } else {
                beginPairing(serverId: host.id)
            }
        }
        return true
    }

    /// A satellite that wants a PIN opens its card; a failed attempt is kept
    /// for the PC's rows when it is theirs to word, and ends a bind waiting
    /// on that PC's link; a scan's failure and a pairing's are already told
    /// by the page and the card.
    private func connectionEvent(_ event: ConnectionEvent) {
        switch event {
        case let .pairingRequired(server): beginPairing(server)
        case let .failure(serverId, failure, attempt): attemptFailed(serverId, failure, attempt)
        case .scanFailed, .pairingFailed: break
        }
    }

    private func attemptFailed(_ id: String, _ failure: ConnectionFailure, _ attempt: AttemptKind) {
        if pendingCustomSatelliteId == id {
            pendingCustomSatelliteId = nil
            customSatelliteCompleted = false
        }
        if isRowNotice(failure, attempt: attempt) {
            recordNotice(failure, for: id)
        }
        guard endsAReach(failure), applyWatch?.connectionId == id else { return }
        advanceApply(.linkFailed)
    }
}

/// Whether a failure is the PC's rows to word: the person's own attempt
/// says why it failed, but for a controller the PC refused (the apply's
/// word on the pad's row) and a scan's failure (the page's); a silent
/// attempt's only when it says what the person must do, never that the PC
/// was merely off.
func isRowNotice(_ failure: ConnectionFailure, attempt: AttemptKind) -> Bool {
    switch attempt {
    case .own: isTheRowsOwnWord(failure)
    case .silent: needsThePerson(failure)
    }
}

private func isTheRowsOwnWord(_ failure: ConnectionFailure) -> Bool {
    switch failure {
    case .controllerNotApplied, .noServersFound, .localNetworkDenied: false
    case .identityChanged, .protocolMismatch, .dishUpdateRequired, .satelliteUpdateRequired, .approvalDeclined,
         .approvalTimedOut, .repairNeeded, .unreachable, .noSharedKey, .sessionRefused, .badSessionMaterial,
         .sessionLinkFailed, .pairingRejected, .dataPathBlocked, .sessionReplaced, .serverBusy,
         .satelliteStopped, .disconnectedOnPC: true
    }
}

/// A failure no retry fixes, which the person must act on.
func needsThePerson(_ failure: ConnectionFailure) -> Bool {
    switch failure {
    case .dataPathBlocked, .sessionReplaced, .identityChanged, .protocolMismatch, .dishUpdateRequired,
         .satelliteUpdateRequired, .repairNeeded, .sessionRefused, .badSessionMaterial, .sessionLinkFailed,
         .serverBusy, .satelliteStopped, .disconnectedOnPC: true
    case .unreachable, .noSharedKey, .approvalDeclined, .approvalTimedOut, .pairingRejected, .controllerNotApplied,
         .noServersFound, .localNetworkDenied: false
    }
}

/// A controller the PC refused is the slot's business, not the link's.
func endsAReach(_ failure: ConnectionFailure) -> Bool {
    failure != .controllerNotApplied
}

/// A latency figure in whole milliseconds; zero until measured.
func wholeMilliseconds(_ latencyMs: Double?) -> Int {
    latencyMs.map { Int($0.rounded()) } ?? 0
}

/// The satellite's own version string; nil for one that reports none.
func satelliteVersion(_ probe: ServerCapabilitiesDTO) -> String? {
    probe.serverVersion.isEmpty ? nil : probe.serverVersion
}
