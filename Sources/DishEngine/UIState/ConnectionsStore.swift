// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// Thin Layer-4 `@Observable` UI store exposing Connections, Sessions, Pairing,
/// Custom Connection, Moonlight, Wake-on-LAN, and Discovery facts & intents
/// (`ERR-R4-17`: 7 flat `@ObservationIgnored` coordinator refs, <= 12 cap).
@MainActor
@Observable
package final class ConnectionsStore {
    @ObservationIgnored private let connections: ConnectionsCoordinator
    @ObservationIgnored private let discovery: DiscoveryCoordinator
    @ObservationIgnored private let pairing: PairingCoordinator
    @ObservationIgnored private let custom: CustomConnectionCoordinator
    @ObservationIgnored private let wol: WakeOnLanCoordinator
    @ObservationIgnored private let lifecycle: AppLifecycleCoordinator
    @ObservationIgnored private let onboarding: OnboardingPreferenceStore
    @ObservationIgnored private let localNetwork: any LocalNetworkAccess

    init(
        connections: ConnectionsCoordinator,
        discovery: DiscoveryCoordinator,
        pairing: PairingCoordinator,
        custom: CustomConnectionCoordinator,
        wol: WakeOnLanCoordinator,
        lifecycle: AppLifecycleCoordinator,
        onboarding: OnboardingPreferenceStore,
        localNetwork: any LocalNetworkAccess
    ) {
        self.connections = connections
        self.discovery = discovery
        self.pairing = pairing
        self.custom = custom
        self.wol = wol
        self.lifecycle = lifecycle
        self.onboarding = onboarding
        self.localNetwork = localNetwork
    }

    // MARK: - Facts

    package var connectionsFacts: ConnectionsFacts {
        ConnectionsFacts(
            paired: connections.pairedFacts,
            found: connections.foundFacts,
            scanning: discovery.isScanningOrDiscovering,
            localNetwork: localNetwork.status,
            localNetworkPrimed: onboarding.state.localNetworkPrimed,
            now: lifecycle.clockNow,
            addedByAddress: custom.addedByAddressFact,
            addedMoonlightByAddress: custom.addedMoonlightByAddressFact,
            networkPath: lifecycle.reachabilityStatus
        )
    }

    package var pairedConnectionsWithoutLatency: [ConnectionFact] {
        connections.pairedFacts
    }

    package var sessionFacts: SessionFacts {
        lifecycle.sessionFacts
    }

    package var liveSessionsWithoutLatency: [SessionFact] {
        lifecycle.liveSessionsWithoutLatency
    }

    package var hasLiveSession: Bool {
        lifecycle.hasLiveSession
    }

    package var hasLiveBoundController: Bool {
        lifecycle.hasLiveBoundController
    }

    package var connectionsBadgeCount: Int {
        lifecycle.connectionsBadgeCount
    }

    package var hasTroubledSession: Bool {
        lifecycle.hasTroubledSession
    }

    package var canScanLocalNetwork: Bool {
        discovery.canScanLocalNetwork
    }

    package var clockNow: Date {
        lifecycle.clockNow
    }

    package var lowPowerDue: Bool {
        lifecycle.lowPowerDue
    }

    package var pairingAttempts: [String: PairingAttempt] {
        pairing.pairingAttempts
    }

    package var openPairing: OpenPairing? {
        pairing.openPairing
    }

    package var openMoonlightPairing: OpenMoonlightPairing? {
        pairing.openMoonlightPairing
    }

    package var activePairingSheetId: String? {
        pairing.activePairingSheetId
    }

    package var moonlightFacts: MoonlightFacts {
        pairing.moonlightFacts
    }

    package var wakingPcIds: Set<String> {
        wol.wakingPcIds
    }

    // MARK: - Narrow Per-PC Queries

    package func liveLatencyMs(for connectionId: String) -> Int? {
        connections.liveLatencyMs(for: connectionId)
    }

    package func activePairing(for serverId: String) -> OpenPairing? {
        pairing.activePairing(for: serverId)
    }

    package func connectionAddressInfo(id: String) -> ConnectionAddressInfo? {
        custom.connectionAddressInfo(id: id)
    }

    package func pcPowerFacts(for pcId: String) -> PcPowerFacts {
        wol.pcPowerFacts(for: pcId)
    }

    package func pcHasLearnedMac(for pcId: String) -> Bool {
        wol.pcHasLearnedMac(for: pcId)
    }

    package func isWakingPc(_ pcId: String) -> Bool {
        wol.isWakingPc(pcId)
    }

    package func hasDualProtocolPeer(for pcId: String) -> Bool {
        wol.hasDualProtocolPeer(for: pcId)
    }

    package func deduplicatedDiscoveredHosts() -> [DeduplicatedHost] {
        wol.deduplicatedDiscoveredHosts()
    }
}

package extension ConnectionsStore {

    // MARK: - Connection & Discovery Intents

    func connect(_ id: String) {
        connections.connect(id)
    }

    func reconnect(_ id: String) {
        connections.reconnect(id)
    }

    func reconnectSession(_ id: String) {
        lifecycle.reconnectSession(id)
    }

    func reconnectAllFailed() {
        lifecycle.reconnectAllFailed()
    }

    func disconnect(_ id: String) {
        connections.disconnect(id)
    }

    @discardableResult
    func disconnectAllSessions() -> Int {
        lifecycle.disconnectAllSessions()
    }

    func forget(_ id: String) {
        connections.forget(id)
    }

    func primeLocalNetwork() {
        discovery.primeLocalNetwork()
    }

    func startScan() {
        discovery.startScan()
    }

    func refreshConnections() async {
        await discovery.refreshConnections()
    }

    // MARK: - Pairing & Custom Connection Intents

    func beginPairing(serverId: String) {
        pairing.beginPairing(serverId: serverId)
    }

    func submitPin(_ serverId: String, pin: String) {
        pairing.submitPin(serverId, pin: pin)
    }

    func newCode(_ serverId: String) {
        pairing.newCode(serverId)
    }

    func cancelPairing(_ serverId: String) {
        pairing.cancelPairing(serverId)
    }

    func renameThisIPhone(_ serverId: String, to name: String) {
        pairing.renameThisIPhone(serverId, to: name)
    }

    @discardableResult
    func addByAddress(_ text: String, udpPort: String = "", prefillPin: String = "") -> Bool {
        custom.addByAddress(text, udpPort: udpPort, prefillPin: prefillPin)
    }

    @discardableResult
    func connectCustomMoonlight(_ text: String) -> Bool {
        custom.connectCustomMoonlight(text)
    }

    @discardableResult
    func probeAndConnectHost(address: String, udpPort: String = "", prefillPin: String = "") -> Bool {
        custom.probeAndConnectHost(address: address, udpPort: udpPort, prefillPin: prefillPin)
    }

    func probeAndConnectHost(
        _ text: String,
        udpPort: String = "",
        forcedProtocol: HostProtocolKind? = nil
    ) async -> HostProtocolKind? {
        await custom.probeAndConnectHost(text, udpPort: udpPort, forcedProtocol: forcedProtocol)
    }

    func cancelCustomConnection() {
        custom.cancelCustomConnection()
    }

    @discardableResult
    func updateConnectionAddress(id: String, address: String, udpPort: String = "") -> String? {
        custom.updateConnectionAddress(id: id, address: address, udpPort: udpPort)
    }

    func setPendingRelayPin(_ pin: String) {
        pairing.setPendingRelayPin(pin)
    }

    // MARK: - Wake-on-LAN & Moonlight Intents

    func wakePc(_ pcId: String) {
        wol.wakePc(pcId)
    }

    func wakeAndPlay(pcId: String, appId: String) {
        wol.wakeAndPlay(pcId: pcId, appId: appId)
    }

    func sleepPc(_ pcId: String) {
        wol.sleepPc(pcId)
    }

    func performMoonlight(_ action: MoonlightRowAction, hostId: String) {
        pairing.performMoonlight(action, hostId: hostId)
    }

    func pickMoonlightApp(_ hostId: String, appId: String) {
        pairing.pickMoonlightApp(hostId, appId: appId)
    }

    func cancelMoonlightPairing(_ hostId: String) {
        pairing.cancelMoonlightPairing(hostId)
    }

    func newMoonlightCode(_ hostId: String) {
        pairing.newMoonlightCode(hostId)
    }

    func scanMoonlightHosts() {
        pairing.scanMoonlightHosts()
    }

    func leftMoonlightHosts() {
        pairing.leftMoonlightHosts()
    }

    @discardableResult
    func addMoonlightHost(_ text: String) -> Bool {
        pairing.addMoonlightHost(text)
    }

    func retryMoonlightSessions() {
        pairing.retryMoonlightSessions()
    }

    func setMoonlightEmulatedType(slotId: String, _ type: Int?) {
        pairing.setMoonlightEmulatedType(slotId: slotId, type)
    }

    // MARK: - Shell Lifecycle & Low-Power Intents

    func setDimAllowed(_ allowed: Bool) {
        lifecycle.setDimAllowed(allowed)
    }

    func lowPowerHandled() {
        lifecycle.lowPowerHandled()
    }

    func setDimCoverActive(_ active: Bool) {
        discovery.setDimCoverActive(active)
    }

    func setPlayCoverActive(_ active: Bool) {
        discovery.setPlayCoverActive(active)
    }

    func touched() {
        lifecycle.touched()
    }
}
