// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// How far one satellite's live link has progressed. The rows' `LinkState`
/// folds pairing and discovery in on top of this.
///
/// - `idle`: no session. `linking`: the handshake is in flight. `live`:
///   acks flowing. `faltering`: live, but the missed-ack count reached the
///   "not responding" threshold. `stale`: acks stopped while a key is still
///   held, and a silent retry is pending.
package enum SessionState: Equatable {
    case idle
    case linking
    case live
    case faltering
    case stale
}

/// The manager's policy callbacks, installed at `markConnected`. The
/// connection observes the wire and calls out; every decision lives in the
/// manager. All three fire on the main actor from the alive tick.
struct SessionHooks {
    /// Five consecutive missed acks.
    var onDead: @MainActor () -> Void = {}
    /// An authenticated close-notify reason byte, raw so an unknown future
    /// reason still routes.
    var onClose: @MainActor (UInt8) -> Void = { _ in }
    /// The enriched ack's epoch or bitmap drifted from the applied belief.
    var reconcile: @MainActor () -> Void = {}
}

/// One live or potential session to a satellite. Owns the UDP client while
/// live; topology rides REST through the manager, never UDP.
@MainActor
@Observable
package final class WifiConnection: Identifiable, FeedbackRouteTarget {

    package let id: String
    private(set) var server: DiscoveredServer
    package internal(set) var state: SessionState = .idle
    /// The pads this session carries, each on its own controller index.
    var slotTable = SatelliteSlotTable()
    /// True while the manager's per-slot PUT or DELETE is in flight.
    var isRegisteringController = false
    /// Dedicated narrow 1 Hz RTT holder observed only by leaf latency readouts.
    @ObservationIgnored package let telemetry = ConnectionTelemetry()
    /// Half the median round trip to 0.1 ms, nil until the first paired ack.
    package var latencyOneWayMs: Double? {
        telemetry.latencyOneWayMs
    }

    /// True once at least one heartbeat ack has paired this session; flips once
    /// per session so reaching/notice observers never wake on steady-state RTT ticks.
    package internal(set) var hasReached = false
    @ObservationIgnored var latencySamples = 0
    var connectionId: String?
    /// A renewal can keep both the connection ID and the UDP client.
    @ObservationIgnored var sessionRevision: UInt64 = 0
    /// The live client, which every bound pad's route holds.
    package private(set) var client: SatelliteClient?
    /// What the last negotiation said about the satellite's version.
    private(set) var protocolCompat: ProtocolCompat = .unknown
    /// This session's capabilities verdict, nil for an unprobed or legacy Satellite.
    private(set) var probedBackendAvailable: Bool?
    /// A refusal outranks a concurrent probe until a successful apply or teardown.
    private(set) var backendApplyUnavailable = false

    /// Effective capabilities-side backend availability for this session.
    package var capabilitiesBackendAvailable: Bool? {
        backendApplyUnavailable ? false : probedBackendAvailable
    }

    /// The version the live session speaks; the floor while no session.
    private(set) var settledProtocolVersion = ProtocolConstants.protocolVersionMin
    /// The version the next pairing or session PUT offers. A 409 whose range
    /// still overlaps ours lowers it, and the lowered offer sticks.
    private(set) var offeredProtocolVersion = ProtocolConstants.protocolVersion
    /// Privacy-isolated count of slots held by other clients (`elsewhere`),
    /// computed from `HeartbeatAck` (`totalActive - popcount(activeBitmap)`).
    package internal(set) var otherSlots = 0
    /// Protocol 5 Windows UIPI pointer refusal active state (`0x0017`).
    package internal(set) var pointerRefused = false
    /// What the last session PUT/capabilities probe said of mouse control.
    package var mouseControlGranted = false {
        didSet {
            client?.mouseControlGranted.set(mouseControlGranted)
        }
    }

    /// Protocol deny reason (`disabledByHost`, `notSupported`, `backendUnavailable`, `denied`).
    package var mouseControlDenyReason: String?
    /// Protocol 6 `hostFeatures.screen` grant; flips the 4-byte heartbeat payload lock-free.
    package var screenGranted = false {
        didSet {
            client?.screenGranted.set(screenGranted)
        }
    }

    /// Protocol 6 `hostFeatures.screen` deny reason (`disabledByHost`, `notSupported`, `backendUnavailable`).
    package var screenDenyReason: String?
    /// True when `/api/server/capabilities` included `host.screen` (false on Satellites older than protocol 6).
    package var hostScreenPresent = false
    /// True when `host.screen.supported` was reported true.
    package var hostScreenSupported = false
    /// True when `host.sound.supported` was reported true.
    package var hostSoundSupported = false
    /// Full D-95 additive `capabilities.host.screen` snapshot for this host.
    package var hostScreenCapabilities = ServerHostScreenCapabilities()
    /// Full D-95 additive `capabilities.host.sound` snapshot for this host.
    package var hostSoundCapabilities = ServerHostSoundCapabilities()
    /// Latest `GET /api/screen` epoch read for this PC; rides protocol 6 HEARTBEATs.
    @ObservationIgnored package var lastScreenEpoch: UInt32 = 0 {
        didSet {
            client?.lastReadScreenEpoch.store(Int64(lastScreenEpoch))
        }
    }

    /// True while a Protocol 5 session-scoped mouse cover is open for this PC.
    package var sessionPointerActive = false
    /// Last authenticated close-notify reason, if the session was closed remotely.
    package private(set) var lastCloseReason: CloseReason?

    /// Publish only a change in bus health to the cards. Keep the raw ack for diagnostics.
    var activeBusClosed = false
    @ObservationIgnored var lastHeartbeatAck: HeartbeatAck? {
        didSet {
            let closed = isSatelliteBackendUnavailable(
                capabilitiesBackendAvailable: nil,
                ackBackendAvailable: lastHeartbeatAck?.backendAvailable,
                ackActiveControllers: lastHeartbeatAck.map { Int($0.activeCount) }
            )
            if closed != activeBusClosed {
                activeBusClosed = closed
            }
        }
    }

    /// The epoch of the topology last applied; -1 while no session.
    @ObservationIgnored var lastAppliedEpoch = -1
    /// Set when the manager's reconcile GET launches, cleared when it lands.
    @ObservationIgnored var reconcileInFlight = false
    /// The controller indices whose descriptor changed while live and wait
    /// for the manager's per-slot PUT or DELETE.
    @ObservationIgnored var pendingIndices: Set<Int> = []
    @ObservationIgnored var syncingIndices: [Int: UInt64] = [:]
    @ObservationIgnored var slotSyncRevision: UInt64 = 0
    /// A bound slot changed while live; the manager converges over REST.
    @ObservationIgnored var onTopologyChanged: (@MainActor () -> Void)?
    /// The send counter crossed the re-key threshold; fires once per approach.
    @ObservationIgnored var onRekeyNeeded: (@MainActor () -> Void)?
    /// Observational relay of a parsed close reason; policy rides the hooks.
    @ObservationIgnored var onSessionClose: (@MainActor (CloseReason) -> Void)?
    /// The live client came or went: the pads' routes hold it.
    @ObservationIgnored var onClientChanged: (@MainActor () -> Void)?
    /// Protocol 6 MSG_SCREEN_STATE (0x0018) reported a screen epoch on 9876.
    @ObservationIgnored var onScreenStateNotice: (@MainActor (UInt32) -> Void)?
    /// The router's routes for this connection's indices, kept for a
    /// reconnect's fresh client.
    @ObservationIgnored var feedbackRoutes: FeedbackRoutes?
    @ObservationIgnored var hooks = SessionHooks()
    @ObservationIgnored let tickIntervalNs: UInt64
    @ObservationIgnored var aliveTask: Task<Void, Never>?
    @ObservationIgnored var rekeyRequested = false

    init(id: String, server: DiscoveredServer, tickIntervalNs: UInt64 = 1_000_000_000) {
        self.id = id
        self.server = server
        self.tickIntervalNs = tickIntervalNs
    }

    package static func idFor(_ server: DiscoveredServer) -> String {
        server.id
    }

    /// Linking, live or faltering: a connect must not restart this.
    var hasSession: Bool {
        state == .live || state == .linking || state == .faltering
    }

    /// Live or faltering: REST may be healthy while UDP acks are lossy, so
    /// converges, re-keys and reconciles still run.
    var hasLiveSession: Bool {
        state == .live || state == .faltering
    }

    func updateServer(_ server: DiscoveredServer) {
        if server != self.server {
            self.server = server
        }
    }

    /// Carries slot assignments, protocol offer, and feedback routes onto a
    /// freshly keyed connection when a legacy satellite's id migrates.
    func adoptMigratedState(from old: WifiConnection) {
        slotTable = old.slotTable
        offeredProtocolVersion = old.offeredProtocolVersion
        feedbackRoutes = old.feedbackRoutes
    }

    func markConnecting() {
        if hasLiveSession {
            return
        }
        state = .linking
    }

    // MARK: - The pads

    /// Every edit of the pads lands here, published once: each index whose
    /// descriptor the edit changed converges while live.
    @discardableResult
    func editSlots<Result>(_ edit: (inout SatelliteSlotTable) -> Result) -> Result {
        let before = slotTable.descriptorsByIndex()
        var table = slotTable
        let result = edit(&table)
        if table != slotTable {
            slotTable = table
        }
        convergeIndices(changedIndices(before, table.descriptorsByIndex()))
        return result
    }

    // MARK: - Protocol version

    func setOfferedProtocolVersion(_ version: Int) {
        offeredProtocolVersion = version
    }

    /// The PUT settled: the frames key off this, and the chip follows.
    func adoptProtocol(_ outcome: ProtocolOutcome) {
        settledProtocolVersion = outcome.settledVersion
        protocolCompat = compatForOutcome(outcome)
    }

    /// A terminal 409: the row keeps saying which end must update.
    func setProtocolCompat(_ compat: ProtocolCompat) {
        protocolCompat = compat
    }

    func setProbedBackendAvailable(_ available: Bool?) {
        if probedBackendAvailable != available {
            probedBackendAvailable = available
        }
    }

    func markBackendApplyUnavailable() {
        if !backendApplyUnavailable {
            backendApplyUnavailable = true
        }
    }

    func markBackendApplySucceeded() {
        if backendApplyUnavailable {
            backendApplyUnavailable = false
        }
        if probedBackendAvailable == false {
            probedBackendAvailable = true
        }
    }

    // MARK: - Session lifecycle

    /// Go live: start the receive loop, the heartbeat and the alive tick.
    /// `epoch` is the PUT response's epoch, the reconcile baseline.
    func markConnected(client: SatelliteClient, connectionId: String, epoch: Int, hooks: SessionHooks) {
        guard state == .linking else { return }
        sessionRevision &+= 1
        self.client = client
        self.connectionId = connectionId
        self.hooks = hooks
        state = .live
        lastHeartbeatAck = nil
        otherSlots = 0
        pointerRefused = false
        lastCloseReason = nil
        lastAppliedEpoch = epoch
        reconcileInFlight = false
        rekeyRequested = false
        telemetry.reset()
        latencySamples = 0
        if hasReached {
            hasReached = false
        }
        installClientHandlers(client)
        client.startReceiveLoop()
        client.startHeartbeat()
        startAliveTick()
        onClientChanged?()
        convergeIndices(slotTable.unappliedIndices)
    }

    private func installClientHandlers(_ client: SatelliteClient) {
        client.mouseControlGranted.set(mouseControlGranted)
        client.screenGranted.set(screenGranted)
        client.lastReadScreenEpoch.store(Int64(lastScreenEpoch))
        client.setFeedbackRoutes(feedbackRoutes)
        client.setSessionCloseHandler { [weak self] reason in
            Task { @MainActor [weak self] in
                self?.lastCloseReason = reason
                self?.onSessionClose?(reason)
            }
        }
        client.setPointerRefusedHandler { [weak self] refused in
            Task { @MainActor [weak self] in
                if self?.pointerRefused != refused {
                    self?.pointerRefused = refused
                }
            }
        }
        client.setScreenStateHandler { [weak self] epoch in
            Task { @MainActor [weak self] in
                self?.onScreenStateNotice?(epoch)
            }
        }
    }

    func markDisconnected() {
        teardown(parkedOn: .idle)
    }

    /// Death-path teardown: the row reads unstable through the backoff
    /// window instead of flicking straight to offline.
    func parkStaleAwaitingRetry() {
        teardown(parkedOn: .stale)
    }

    private func teardown(parkedOn endState: SessionState) {
        let existing = client
        let nothingToTearDown = state == .idle && existing == nil && endState == .idle
            && probedBackendAvailable == nil && !backendApplyUnavailable
        if nothingToTearDown {
            return
        }
        sessionRevision &+= 1
        aliveTask?.cancel()
        aliveTask = nil
        isRegisteringController = false
        existing?.closeSocketAsync()
        client = nil
        connectionId = nil
        lastHeartbeatAck = nil
        probedBackendAvailable = nil
        backendApplyUnavailable = false
        otherSlots = 0
        pointerRefused = false
        mouseControlGranted = false
        screenGranted = false
        screenDenyReason = nil
        hostScreenCapabilities = ServerHostScreenCapabilities()
        hostSoundCapabilities = ServerHostSoundCapabilities()
        lastScreenEpoch = 0
        lastAppliedEpoch = -1
        reconcileInFlight = false
        pendingIndices = []
        syncingIndices = [:]
        slotTable.clearApplied()
        hooks = SessionHooks()
        telemetry.reset()
        latencySamples = 0
        if hasReached {
            hasReached = false
        }
        state = endState
        if existing != nil {
            onClientChanged?()
        }
    }
}
