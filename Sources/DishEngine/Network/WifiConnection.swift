// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// One live or potential session to a satellite. Owns the UDP client while
/// live; topology rides REST through the manager, never UDP.
@MainActor
@Observable
package final class WifiConnection: Identifiable, FeedbackRouteTarget {
    package let id: String
    private(set) var server: DiscoveredServer
    package private(set) var state: SessionState = .idle
    private(set) var slotTable = SatelliteSlotTable()
    private(set) var isRegisteringController = false
    private(set) var connectionId: String?
    package private(set) var client: SatelliteClient?
    private(set) var proto = WifiProtocolState()
    private(set) var grants = WifiSessionGrants()
    private(set) var health = WifiSessionHealth()

    @ObservationIgnored package let telemetry = ConnectionTelemetry()
    @ObservationIgnored let tickIntervalNs: UInt64
    @ObservationIgnored private var runtime = WifiConnectionRuntime()

    init(id: String, server: DiscoveredServer, tickIntervalNs: UInt64 = 1_000_000_000) {
        self.id = id
        self.server = server
        self.tickIntervalNs = tickIntervalNs
    }

    package static func idFor(_ server: DiscoveredServer) -> String {
        server.id
    }

    var hasSession: Bool {
        state == .live || state == .linking || state == .faltering
    }

    var hasLiveSession: Bool {
        state == .live || state == .faltering
    }

    func updateServer(_ server: DiscoveredServer) {
        if server != self.server {
            self.server = server
        }
    }

    func adoptMigratedState(from old: WifiConnection) {
        slotTable = old.slotTable
        proto.offeredVersion = old.proto.offeredVersion
        runtime.feedbackRoutes = old.runtime.feedbackRoutes
    }

    func markConnecting() {
        if hasLiveSession {
            return
        }
        state = .linking
    }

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

    func setOfferedProtocolVersion(_ version: Int) {
        proto.offeredVersion = version
    }

    func adoptProtocol(_ outcome: ProtocolOutcome) {
        proto.settledVersion = outcome.settledVersion
        proto.compat = compatForOutcome(outcome)
    }

    func setProtocolCompat(_ compat: ProtocolCompat) {
        proto.compat = compat
    }

    func setProbedBackendAvailable(_ available: Bool?) {
        if proto.probedBackendAvailable != available {
            proto.probedBackendAvailable = available
        }
    }

    func markBackendApplyUnavailable() {
        if !proto.backendApplyUnavailable {
            proto.backendApplyUnavailable = true
        }
    }

    func markBackendApplySucceeded() {
        if proto.backendApplyUnavailable {
            proto.backendApplyUnavailable = false
        }
        if proto.probedBackendAvailable == false {
            proto.probedBackendAvailable = true
        }
    }

    func markConnected(client: SatelliteClient, connectionId: String, epoch: Int, hooks: SessionHooks) {
        guard state == .linking else { return }
        runtime.sessionRevision &+= 1
        self.client = client
        self.connectionId = connectionId
        runtime.hooks = hooks
        state = .live
        runtime.lastHeartbeatAck = nil
        health = WifiSessionHealth()
        runtime.lastAppliedEpoch = epoch
        runtime.reconcileInFlight = false
        runtime.rekeyRequested = false
        telemetry.reset()
        runtime.latencySamples = 0
        installClientHandlers(client)
        client.startReceiveLoop()
        client.startHeartbeat()
        startAliveTick()
        runtime.onClientChanged?()
        convergeIndices(slotTable.unappliedIndices)
    }

    func markDisconnected() {
        teardown(parkedOn: .idle)
    }

    func parkStaleAwaitingRetry() {
        teardown(parkedOn: .stale)
    }

    func setSessionState(_ next: SessionState) {
        state = next
    }

    func setConnectionId(_ id: String?) {
        connectionId = id
    }

    func setRegisteringController(_ registering: Bool) {
        isRegisteringController = registering
    }

    func mutateGrants(_ edit: (inout WifiSessionGrants) -> Void) {
        edit(&grants)
    }

    func mutateHealth(_ edit: (inout WifiSessionHealth) -> Void) {
        edit(&health)
    }

    func readRuntime<T>(_ read: (WifiConnectionRuntime) -> T) -> T {
        read(runtime)
    }

    func mutateRuntime<T>(_ edit: (inout WifiConnectionRuntime) -> T) -> T {
        edit(&runtime)
    }

    private func installClientHandlers(_ client: SatelliteClient) {
        client.mouseControlGranted.store(grants.mouseControlGranted, ordering: .releasing)
        client.screenGranted.store(grants.screenGranted, ordering: .releasing)
        client.lastReadScreenEpoch.store(Int64(runtime.lastScreenEpoch), ordering: .releasing)
        client.setFeedbackRoutes(runtime.feedbackRoutes)
        client.setSessionCloseHandler { [weak self] reason in
            Task { @MainActor [weak self] in
                self?.health.lastCloseReason = reason
                self?.runtime.onSessionClose?(reason)
            }
        }
        client.setPointerRefusedHandler { [weak self] refused in
            Task { @MainActor [weak self] in
                if self?.health.pointerRefused != refused {
                    self?.health.pointerRefused = refused
                }
            }
        }
        client.setScreenStateHandler { [weak self] epoch in
            Task { @MainActor [weak self] in
                self?.runtime.onScreenStateNotice?(epoch)
            }
        }
    }

    private func teardown(parkedOn endState: SessionState) {
        let existing = client
        let nothingToTearDown = state == .idle && existing == nil && endState == .idle
            && proto.probedBackendAvailable == nil && !proto.backendApplyUnavailable
        if nothingToTearDown {
            return
        }
        runtime.sessionRevision &+= 1
        runtime.aliveTask?.cancel()
        runtime.aliveTask = nil
        isRegisteringController = false
        existing?.closeSocketAsync()
        client = nil
        connectionId = nil
        runtime.lastHeartbeatAck = nil
        proto.probedBackendAvailable = nil
        proto.backendApplyUnavailable = false
        health = WifiSessionHealth()
        grants.mouseControlGranted = false
        grants.screenGranted = false
        grants.screenDenyReason = nil
        grants.hostScreenCapabilities = ServerHostScreenCapabilities()
        grants.hostSoundCapabilities = ServerHostSoundCapabilities()
        runtime.lastScreenEpoch = 0
        runtime.lastAppliedEpoch = -1
        runtime.reconcileInFlight = false
        runtime.pendingIndices = []
        runtime.syncingIndices = [:]
        slotTable.clearApplied()
        runtime.hooks = SessionHooks()
        telemetry.reset()
        runtime.latencySamples = 0
        state = endState
        if existing != nil {
            runtime.onClientChanged?()
        }
    }
}

package extension WifiConnection {
    var latencyOneWayMs: Double? {
        telemetry.latencyOneWayMs
    }

    var hasReached: Bool {
        get { health.hasReached }
        set { health.hasReached = newValue }
    }

    var capabilitiesBackendAvailable: Bool? {
        proto.backendApplyUnavailable ? false : proto.probedBackendAvailable
    }

    var otherSlots: Int {
        get { health.otherSlots }
        set { mutateHealth { $0.otherSlots = newValue } }
    }

    var pointerRefused: Bool {
        get { health.pointerRefused }
        set { mutateHealth { $0.pointerRefused = newValue } }
    }

    var mouseControlGranted: Bool {
        get { grants.mouseControlGranted }
        set {
            mutateGrants { $0.mouseControlGranted = newValue }
            client?.mouseControlGranted.store(newValue, ordering: .releasing)
        }
    }

    var mouseControlDenyReason: String? {
        get { grants.mouseControlDenyReason }
        set { mutateGrants { $0.mouseControlDenyReason = newValue } }
    }

    var screenGranted: Bool {
        get { grants.screenGranted }
        set {
            mutateGrants { $0.screenGranted = newValue }
            client?.screenGranted.store(newValue, ordering: .releasing)
        }
    }

    var screenDenyReason: String? {
        get { grants.screenDenyReason }
        set { mutateGrants { $0.screenDenyReason = newValue } }
    }

    var hostScreenPresent: Bool {
        get { grants.hostScreenPresent }
        set { mutateGrants { $0.hostScreenPresent = newValue } }
    }

    var hostScreenSupported: Bool {
        get { grants.hostScreenSupported }
        set { mutateGrants { $0.hostScreenSupported = newValue } }
    }

    var hostSoundSupported: Bool {
        get { grants.hostSoundSupported }
        set { mutateGrants { $0.hostSoundSupported = newValue } }
    }

    var hostScreenCapabilities: ServerHostScreenCapabilities {
        get { grants.hostScreenCapabilities }
        set { mutateGrants { $0.hostScreenCapabilities = newValue } }
    }

    var hostSoundCapabilities: ServerHostSoundCapabilities {
        get { grants.hostSoundCapabilities }
        set { mutateGrants { $0.hostSoundCapabilities = newValue } }
    }

    var lastScreenEpoch: UInt32 {
        get { readRuntime(\.lastScreenEpoch) }
        set {
            mutateRuntime { $0.lastScreenEpoch = newValue }
            client?.lastReadScreenEpoch.store(Int64(newValue), ordering: .releasing)
        }
    }

    var sessionPointerActive: Bool {
        get { grants.sessionPointerActive }
        set { mutateGrants { $0.sessionPointerActive = newValue } }
    }

    var lastCloseReason: CloseReason? {
        health.lastCloseReason
    }

    func setFeedbackRoutes(_ routes: FeedbackRoutes) {
        mutateRuntime { $0.feedbackRoutes = routes }
        client?.setFeedbackRoutes(routes)
    }
}

extension WifiConnection {
    var latencySamples: Int {
        get { readRuntime(\.latencySamples) }
        set { mutateRuntime { $0.latencySamples = newValue } }
    }

    var sessionRevision: UInt64 {
        get { readRuntime(\.sessionRevision) }
        set { mutateRuntime { $0.sessionRevision = newValue } }
    }

    var protocolCompat: ProtocolCompat {
        proto.compat
    }

    var probedBackendAvailable: Bool? {
        proto.probedBackendAvailable
    }

    var backendApplyUnavailable: Bool {
        proto.backendApplyUnavailable
    }

    var settledProtocolVersion: Int {
        proto.settledVersion
    }

    var offeredProtocolVersion: Int {
        proto.offeredVersion
    }

    var activeBusClosed: Bool {
        health.activeBusClosed
    }

    var lastHeartbeatAck: HeartbeatAck? {
        get { readRuntime(\.lastHeartbeatAck) }
        set {
            mutateRuntime { $0.lastHeartbeatAck = newValue }
            let closed = isSatelliteBackendUnavailable(
                capabilitiesBackendAvailable: nil,
                ackBackendAvailable: newValue?.backendAvailable,
                ackActiveControllers: newValue.map { Int($0.activeCount) }
            )
            if closed != health.activeBusClosed {
                mutateHealth { $0.activeBusClosed = closed }
            }
        }
    }

    var lastAppliedEpoch: Int {
        get { readRuntime(\.lastAppliedEpoch) }
        set { mutateRuntime { $0.lastAppliedEpoch = newValue } }
    }

    var reconcileInFlight: Bool {
        get { readRuntime(\.reconcileInFlight) }
        set { mutateRuntime { $0.reconcileInFlight = newValue } }
    }

    var onTopologyChanged: (@MainActor () -> Void)? {
        get { readRuntime(\.onTopologyChanged) }
        set { mutateRuntime { $0.onTopologyChanged = newValue } }
    }

    var onRekeyNeeded: (@MainActor () -> Void)? {
        get { readRuntime(\.onRekeyNeeded) }
        set { mutateRuntime { $0.onRekeyNeeded = newValue } }
    }

    var onSessionClose: (@MainActor (CloseReason) -> Void)? {
        get { readRuntime(\.onSessionClose) }
        set { mutateRuntime { $0.onSessionClose = newValue } }
    }

    var onClientChanged: (@MainActor () -> Void)? {
        get { readRuntime(\.onClientChanged) }
        set { mutateRuntime { $0.onClientChanged = newValue } }
    }

    var onScreenStateNotice: (@MainActor (UInt32) -> Void)? {
        get { readRuntime(\.onScreenStateNotice) }
        set { mutateRuntime { $0.onScreenStateNotice = newValue } }
    }

    var hasFeedbackRoutes: Bool {
        readRuntime(\.feedbackRoutes) != nil
    }
}
