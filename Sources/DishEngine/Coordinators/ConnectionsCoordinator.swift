// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// Layer-3 non-`@Observable` coordinator owning paired/found PC facts, attempt
/// failure notices, user-initiated reaching state, and Satellite/Moonlight
/// connect/reconnect/disconnect/forget intents.
@MainActor
package final class ConnectionsCoordinator {
    let attemptNotices = StateSource<[String: ConnectionFailure]>(initial: [:])
    let reaching = StateSource<Set<String>>(initial: [])

    private let network: NetworkStack
    private let onboarding: OnboardingPreferenceStore
    private let screen: ScreenSessionManager
    private var hooks = Hooks()

    var onHostForgotten: (@MainActor (String) -> Void)?

    struct Hooks {
        var onPairingRequired: (@MainActor (DiscoveredServer) -> Void)?
        var onSlotRefused: (@MainActor (String) -> Void)?
        var onSlotConfirmed: (@MainActor (String, String) -> Void)?
        var onClientChanged: (@MainActor () -> Void)?
        var onPoolChanged: (@MainActor () -> Void)?
        var onLinksMoved: (@MainActor () -> Void)?
        var onAttemptFailed: (@MainActor (String, ConnectionFailure) -> Void)?
        var onDismissFailedApply: (@MainActor (String) -> Void)?
        var onForgetSatellite: (@MainActor (String) -> Void)?
        var onDisconnectMoonlight: (@MainActor (String) -> Void)?
        var onForgetMoonlight: (@MainActor (String) -> Void)?
        var readWakePhase: (@MainActor (String) -> PcWakePhase)?
        var readHasLearnedMac: (@MainActor (String) -> Bool)?
    }

    package init(
        network: NetworkStack,
        onboarding: OnboardingPreferenceStore,
        screen: ScreenSessionManager
    ) {
        self.network = network
        self.onboarding = onboarding
        self.screen = screen
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
    }

    func wireNetwork() {
        let wifi = network.wifi
        wifi.onEvent = { [weak self] event in self?.connectionEvent(event) }
        wifi.onSlotRegistrationFailed = { [weak self] slotId in self?.hooks.onSlotRefused?(slotId) }
        wifi.onSlotApplied = { [weak self] connId, slotId in self?.hooks.onSlotConfirmed?(connId, slotId) }
        wifi.onClientChanged = { [weak self] in self?.hooks.onClientChanged?() }
        wifi.onPoolChanged = { [weak self] in self?.hooks.onPoolChanged?() }
        if onboarding.state.localNetworkPrimed {
            wifi.autoReconnectAll()
        }
    }

    var pairedFacts: [ConnectionFact] {
        let rememberedWifi = Set(network.wifi.remembered().map(\.id))
        let rememberedMoonlight = Set(network.moonlight.rememberedHosts.filter { $0.paired || $0.refused }.map(\.id))
        let allowed = rememberedWifi.union(rememberedMoonlight)
        return network.hub.connectionsWithoutLatency
            .filter { allowed.contains($0.id) && $0.record != .unpaired }
            .map(pairedFact)
    }

    func liveLatencyMs(for connectionId: String) -> Int? {
        network.hub.liveLatencyMs(for: connectionId).map(wholeMilliseconds)
    }

    var foundFacts: [ConnectionFact] {
        let pairedSat = Set(network.hub.connectionsWithoutLatency.filter { $0.kind == .satellite && $0.record != .unpaired }.map(\.id))
        let heard = network.wifi.discoveredServers
        let heardIds = Set(heard.map(\.id))
        let typed = network.wifi.connections.values.map(\.server)
            .filter { $0.source == .manual && !heardIds.contains($0.id) }
            .sorted { $0.id < $1.id }
        let seenSat = heardIds.union(typed.map(\.id))
        let unpairedSat = network.wifi.remembered()
            .filter { !pairedSat.contains($0.id) && !seenSat.contains($0.id) }
            .map { $0.toDiscovered() }
        let satelliteRows = (heard + typed + unpairedSat)
            .filter { !pairedSat.contains($0.id) }
            .map { foundFact($0, heard: heardIds.contains($0.id)) }

        let pairedMl = Set(network.moonlight.rememberedHosts.filter { $0.paired || $0.refused }.map(\.id))
        let heardMl = network.moonlight.discoveredHosts
        let heardMlIds = Set(heardMl.map(\.id))
        let manualMl = network.moonlight.rememberedHosts.filter { !$0.paired && !$0.refused && !heardMlIds.contains($0.id) }.map(\.host)
        let moonlightRows = (heardMl + manualMl).filter { !pairedMl.contains($0.id) }
            .map { foundMoonlightFact($0, heard: heardMlIds.contains($0.id)) }

        return (satelliteRows + moonlightRows).sorted { lhs, rhs in
            if lhs.state.isOffline != rhs.state.isOffline {
                return !lhs.state.isOffline
            }
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            return order != .orderedSame ? order == .orderedAscending : (lhs.kind != rhs.kind ? lhs.kind == .satellite : lhs.id < rhs.id)
        }
    }

    func poolLive(_ id: String) -> LinkState {
        network.hub.summary(id)?.live ?? .saved
    }

    func recordNotice(_ failure: ConnectionFailure, for id: String) {
        attemptNotices.updateState { $0.merging([id: failure]) { _, latest in latest } }
    }

    func clearNotice(_ id: String) {
        attemptNotices.updateState { $0.filter { $0.key != id } }
    }

    func clearNoticesOfLiveRows() {
        for conn in network.wifi.connections.values where conn.hasLiveSession && conn.hasReached {
            clearNotice(conn.id)
        }
    }

    func startReaching(_ id: String) {
        reaching.updateState { $0.union([id]) }
    }

    func stopReaching(_ id: String) {
        reaching.updateState { $0.subtracting([id]) }
    }

    func followReaching() {
        withObservationTracking {
            for conn in network.wifi.connections.values {
                _ = conn.state
                _ = conn.hasReached
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.linksMoved() }
        }
    }

    func connect(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            network.moonlight.retrySessions(hostId: id)
            return
        }
        guard let server = network.wifi.knownServer(id) else { return }
        clearNotice(id)
        hooks.onDismissFailedApply?(id)
        startReaching(id)
        network.wifi.connect(to: server)
    }

    func reconnect(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            network.moonlight.retrySessions(hostId: id)
            return
        }
        if network.hub.summary(id)?.live == .unstable {
            network.wifi.disconnect(id: id)
        }
        connect(id)
    }

    func disconnect(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            hooks.onDisconnectMoonlight?(id)
            return
        }
        stopReaching(id)
        screen.handleConnectionDropped(pcId: id, explicit: true)
        network.wifi.disconnect(id: id, suppressAutoReconnect: true)
    }

    func forget(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            hooks.onForgetMoonlight?(id)
            onHostForgotten?(id)
            return
        }
        stopReaching(id)
        clearNotice(id)
        screen.handleConnectionDropped(pcId: id, explicit: true)
        hooks.onForgetSatellite?(id)
        network.hub.forgetBindings(of: id)
        network.wifi.forget(id: id)
        onHostForgotten?(id)
    }

    private func linksMoved() {
        let pool = network.wifi.connections
        reaching.updateState { ids in ids.filter { pool[$0]?.state == .linking } }
        clearNoticesOfLiveRows()
        hooks.onLinksMoved?()
        followReaching()
    }

    private func connectionEvent(_ event: ConnectionEvent) {
        switch event {
        case let .pairingRequired(server): hooks.onPairingRequired?(server)
        case let .failure(serverId, failure, attempt): attemptFailed(serverId, failure, attempt)
        case .scanFailed, .pairingFailed: break
        }
    }

    private func attemptFailed(_ id: String, _ failure: ConnectionFailure, _ attempt: AttemptKind) {
        if isRowNotice(failure, attempt: attempt) {
            recordNotice(failure, for: id)
        }
        hooks.onAttemptFailed?(id, failure)
    }
}

private extension ConnectionsCoordinator {
    func foundFact(_ server: DiscoveredServer, heard: Bool) -> ConnectionFact {
        let live = poolLive(server.id)
        let isRemembered = network.wifi.rememberedServer(id: server.id) != nil
        return ConnectionFact(
            id: server.id,
            name: server.name,
            address: server.ip,
            kind: .satellite,
            state: foundState(live, heard: heard, remembered: isRemembered, lastSeen: network.wifi.store.lastSeen(server.id)),
            record: .unpaired,
            notice: attemptNotice(attemptNotices.state[server.id], live: live),
            activePairingPin: activeAwaitingPin(for: server.id)
        )
    }

    func activeAwaitingPin(for serverId: String) -> String? {
        guard let attempt = network.wifi.pairingAttempts.state[serverId],
              attempt.phase == .awaiting, !attempt.clientPin.isEmpty else { return nil }
        return attempt.clientPin
    }

    func foundMoonlightFact(_ host: MoonlightHost, heard: Bool) -> ConnectionFact {
        let live = poolLive(host.id)
        let isRemembered = network.moonlight.rememberedHost(id: host.id) != nil
        return ConnectionFact(
            id: host.id,
            name: host.name.isEmpty ? host.address : host.name,
            address: host.address,
            kind: .moonlight,
            state: foundState(live, heard: heard, remembered: isRemembered, lastSeen: nil),
            record: .unpaired,
            notice: nil
        )
    }

    func foundState(_ live: LinkState, heard: Bool, remembered: Bool, lastSeen: Date?) -> ConnectionState {
        if live == .connecting {
            return .connecting
        }
        return !heard && live == .saved && remembered ? .offline(lastSeen: lastSeen) : .needsPairing
    }

    func pairedFact(_ row: ConnectionSummary) -> ConnectionFact {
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
            record: row.record,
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
            backendUnavailable: row.kind == .satellite && row.live == .connected
                && (conn?.capabilitiesBackendAvailable == false || conn?.activeBusClosed == true),
            takenOver: takenOver,
            ready: row.live == .ready,
            activePairingPin: activeAwaitingPin(for: row.id),
            wakePhase: hooks.readWakePhase?(row.id) ?? .idle,
            hasLearnedMac: hooks.readHasLearnedMac?(row.id) ?? false
        )
    }

    func sessionProtocolVersion(_ row: ConnectionSummary) -> Int? {
        guard sessionIsUp(row.live) else { return nil }
        return network.wifi.get(row.id)?.settledProtocolVersion
    }

    func connectionState(_ row: ConnectionSummary) -> ConnectionState {
        switch row.live {
        case .connected: .online(latencyMs: wholeMilliseconds(row.latencyMs), controllers: row.boundSlotIds.count)
        case .unstable: .unsteady(latencyMs: wholeMilliseconds(row.latencyMs), controllers: row.boundSlotIds.count)
        case .connecting: .connecting
        case .found, .stale: .needsPairing
        case .saved, .ready: .offline(lastSeen: network.wifi.store.lastSeen(row.id))
        }
    }
}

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
         .approvalTimedOut, .pairingWindowClosed, .pairingRateLimited, .repairNeeded, .unreachable, .noSharedKey,
         .sessionRefused, .badSessionMaterial, .sessionLinkFailed, .pairingRejected, .dataPathBlocked,
         .sessionReplaced, .serverBusy, .satelliteStopped, .disconnectedOnPC: true
    }
}

func needsThePerson(_ failure: ConnectionFailure) -> Bool {
    switch failure {
    case .dataPathBlocked, .sessionReplaced, .identityChanged, .protocolMismatch, .dishUpdateRequired,
         .satelliteUpdateRequired, .repairNeeded, .sessionRefused, .badSessionMaterial, .sessionLinkFailed,
         .serverBusy, .satelliteStopped, .disconnectedOnPC: true
    case .unreachable, .noSharedKey, .approvalDeclined, .approvalTimedOut, .pairingWindowClosed,
         .pairingRateLimited, .pairingRejected, .controllerNotApplied, .noServersFound, .localNetworkDenied: false
    }
}

func endsAReach(_ failure: ConnectionFailure) -> Bool {
    failure != .controllerNotApplied
}

func wholeMilliseconds(_ latencyMs: Double?) -> Int {
    latencyMs.map { Int($0.rounded()) } ?? 0
}

func satelliteVersion(_ probe: ServerCapabilitiesDTO) -> String? {
    probe.serverVersion.isEmpty ? nil : probe.serverVersion
}
