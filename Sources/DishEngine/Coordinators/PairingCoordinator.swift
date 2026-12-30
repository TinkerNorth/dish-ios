// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// The open pairing card: its satellite, where its pairing stands, and how
/// long the satellite keeps an operator request before it expires.
package struct OpenPairing: Equatable {
    package let server: DiscoveredServer
    package let attempt: PairingAttempt
    package let requestTimeoutMs: Int

    package init(
        server: DiscoveredServer,
        attempt: PairingAttempt,
        requestTimeoutMs: Int = WifiConnectionManager.ApprovalPolling.standard.timeoutMs
    ) {
        self.server = server
        self.attempt = attempt
        self.requestTimeoutMs = requestTimeoutMs
    }
}

/// The open Moonlight pairing card shown inside `PairSheet` when pairing a
/// discovered or custom Moonlight host from Home or Connections.
package struct OpenMoonlightPairing: Equatable {
    package let host: MoonlightHost
    package let pin: String?
    package let inFlight: Bool
    package let failure: MoonlightPairingFailure?

    package init(host: MoonlightHost, pin: String?, inFlight: Bool, failure: MoonlightPairingFailure?) {
        self.host = host
        self.pin = pin
        self.inFlight = inFlight
        self.failure = failure
    }
}

/// The Moonlight host that minted a PIN, as its row's card shows it.
package struct MoonlightPinPrompt: Equatable, Identifiable {
    package let host: MoonlightHost
    package let pin: String

    package init(host: MoonlightHost, pin: String) {
        self.host = host
        self.pin = pin
    }

    package var id: String {
        host.id
    }
}

/// The Moonlight hosts' facts the page draws.
package struct MoonlightFacts: Equatable {
    package var hosts: [ConnectionSummary] = []
    package var discovered: [MoonlightHost] = []
    package var scanning = false
    package var pairingInFlight: Set<String> = []
    package var phases: [String: MoonlightSessionPhase] = [:]
    package var apps: [String: [MoonlightApp]] = [:]
    package var pickedApps: [String: String] = [:]
    package var pin: MoonlightPinPrompt?
    package var lastEvent: MoonlightConnectionEvent?

    package init(
        hosts: [ConnectionSummary] = [],
        discovered: [MoonlightHost] = [],
        scanning: Bool = false,
        pairingInFlight: Set<String> = [],
        phases: [String: MoonlightSessionPhase] = [:],
        apps: [String: [MoonlightApp]] = [:],
        pickedApps: [String: String] = [:],
        pin: MoonlightPinPrompt? = nil,
        lastEvent: MoonlightConnectionEvent? = nil
    ) {
        self.hosts = hosts
        self.discovered = discovered
        self.scanning = scanning
        self.pairingInFlight = pairingInFlight
        self.phases = phases
        self.apps = apps
        self.pickedApps = pickedApps
        self.pin = pin
        self.lastEvent = lastEvent
    }
}

/// What a Moonlight host's row offers besides Forget; the page words each.
package enum MoonlightRowAction: Equatable {
    case pair
    case rePair
    case disconnect
    case reconnect
    case startSession
    case retry
    case quitApp
}

/// Layer-3 non-`@Observable` coordinator owning Satellite Path A / Path B pairing
/// sheets, Moonlight PIN pairing lifecycle, and Moonlight host management intents.
@MainActor
package final class PairingCoordinator {
    private let pairingTargetSource = StateSource<DiscoveredServer?>(initial: nil)
    private let moonlightTargetIdSource = StateSource<String?>(initial: nil)
    private let moonlightFailureSource = StateSource<MoonlightPairingFailure?>(initial: nil)
    private let moonlightPinSource = StateSource<MoonlightPinPrompt?>(initial: nil)
    private let lastMoonlightEventSource = StateSource<MoonlightConnectionEvent?>(initial: nil)

    private let network: NetworkStack
    private let screen: ScreenSessionManager
    private let device: DevicePreferenceStore
    private var pendingRelayPin: String?
    private var hooks = Hooks()

    struct Hooks {
        var onMoonlightPoolChanged: (@MainActor () -> Void)?
        var onResolveMoonlightLaunch: (@MainActor (String, String) -> (MoonlightStreamConfig, Bool, Bool))?
        var onClearLiveSessionOverrides: (@MainActor (String) -> Void)?
        var onMoonlightPaired: (@MainActor (String) -> Void)?
        var onSatellitePairingStarted: (@MainActor (String) -> Void)?
        var onPairingCancelled: (@MainActor (String) -> Void)?
        var onForgetMoonlightHost: (@MainActor (String) -> Void)?
        var onRefreshRouting: (@MainActor () -> Void)?
    }

    package init(
        network: NetworkStack,
        screen: ScreenSessionManager,
        device: DevicePreferenceStore
    ) {
        self.network = network
        self.screen = screen
        self.device = device
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
    }

    func wireMoonlight() {
        network.moonlight.onEvent = { [weak self] event in self?.handleMoonlight(event) }
        network.moonlight.onPoolChanged = { [weak self] in self?.hooks.onMoonlightPoolChanged?() }
        network.moonlight.resolveStreamConfig = { [weak self] hostId, appId in
            guard let self, let resolved = hooks.onResolveMoonlightLaunch?(hostId, appId) else {
                return (MoonlightStreamConfig(), false, false)
            }
            return resolved
        }
        network.moonlight.onVideoSurfaceEvent = { [weak self] opened, hostId in
            guard let self else { return }
            if opened {
                screen.emitEvent(.openPictureSurface(pcId: hostId))
            } else {
                hooks.onClearLiveSessionOverrides?(hostId)
                screen.emitEvent(.closePictureSurface(pcId: hostId))
            }
        }
    }

    var pairingTarget: DiscoveredServer? {
        pairingTargetSource.state
    }

    var moonlightPairingTargetId: String? {
        moonlightTargetIdSource.state
    }

    var moonlightPin: MoonlightPinPrompt? {
        moonlightPinSource.state
    }

    var lastMoonlightEvent: MoonlightConnectionEvent? {
        lastMoonlightEventSource.state
    }

    var pairingAttempts: [String: PairingAttempt] {
        network.wifi.pairingAttempts.state
    }

    func activePairing(for serverId: String) -> OpenPairing? {
        guard !ConnectionHub.isMoonlight(serverId),
              let attempt = pairingAttempts[serverId],
              let server = resolvePairingServer(serverId) else { return nil }
        return OpenPairing(server: server, attempt: attempt, requestTimeoutMs: network.wifi.approvalPolling.timeoutMs)
    }

    var openPairing: OpenPairing? {
        guard let server = pairingTarget, let attempt = pairingAttempts[server.id] else { return nil }
        return OpenPairing(server: server, attempt: attempt, requestTimeoutMs: network.wifi.approvalPolling.timeoutMs)
    }

    var openMoonlightPairing: OpenMoonlightPairing? {
        guard let targetId = moonlightPairingTargetId,
              let host = network.moonlight.hostFor(targetId) else { return nil }
        let pin = moonlightPin?.host.id == targetId ? moonlightPin?.pin : nil
        return OpenMoonlightPairing(
            host: host,
            pin: pin,
            inFlight: network.moonlight.pairingInFlight.contains(targetId),
            failure: moonlightFailureSource.state
        )
    }

    var activePairingSheetId: String? {
        openPairing?.server.id ?? moonlightPairingTargetId
    }

    var moonlightFacts: MoonlightFacts {
        let moonlight = network.moonlight
        return MoonlightFacts(
            hosts: network.hub.connections.filter { $0.kind == .moonlight },
            discovered: moonlight.discoveredHosts,
            scanning: moonlight.isScanning || moonlight.isContinuousDiscoveryActive,
            pairingInFlight: moonlight.pairingInFlight,
            phases: moonlight.connections.mapValues(\.phase),
            apps: moonlight.hostApps,
            pickedApps: Dictionary(uniqueKeysWithValues: moonlight.rememberedHosts.map { ($0.id, $0.lastAppId) }),
            pin: moonlightPin,
            lastEvent: lastMoonlightEvent
        )
    }

    func setPendingRelayPin(_ pin: String) {
        let trimmed = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingRelayPin = trimmed.isEmpty ? nil : trimmed
    }

    func clearPendingRelayPin() {
        pendingRelayPin = nil
    }

    func beginPairing(serverId: String) {
        if ConnectionHub.isMoonlight(serverId) {
            closeCard(otherThan: serverId)
            moonlightFailureSource.setState(nil)
            moonlightTargetIdSource.setState(serverId)
            pairMoonlight(serverId)
            return
        }
        guard let server = resolvePairingServer(serverId) else { return }
        if let existing = pairingAttempts[server.id], existing.phase == .awaiting, !existing.clientPin.isEmpty {
            closeCard(otherThan: server.id)
            pairingTargetSource.setState(server)
            return
        }
        beginPairing(server)
    }

    func beginPairing(_ server: DiscoveredServer, excludingPin previousPin: String? = nil) {
        hooks.onSatellitePairingStarted?(server.id)
        closeCard(otherThan: server.id)
        network.wifi.pairWithClientPin(server, clientPin: PairingClient.generateClientPin(excluding: previousPin))
        pairingTargetSource.setState(server)
        if let relayPin = pendingRelayPin {
            pendingRelayPin = nil
            network.wifi.pairWithPin(server, pin: relayPin)
        }
    }

    func submitPin(_ serverId: String, pin: String) {
        guard !ConnectionHub.isMoonlight(serverId), let server = resolvePairingServer(serverId) else { return }
        network.wifi.pairWithPin(server, pin: pin)
    }

    func newCode(_ serverId: String) {
        if ConnectionHub.isMoonlight(serverId) {
            moonlightFailureSource.setState(nil)
            newMoonlightCode(serverId)
            return
        }
        let previousPin = pairingAttempts[serverId]?.clientPin
        let cachedServer = resolvePairingServer(serverId)
        network.wifi.cancelApproval(serverId)
        guard let server = cachedServer ?? network.wifi.knownServer(serverId) else { return }
        beginPairing(server, excludingPin: previousPin)
    }

    func cancelPairing(_ serverId: String) {
        hooks.onPairingCancelled?(serverId)
        if ConnectionHub.isMoonlight(serverId) {
            cancelMoonlightPairing(serverId)
            closeMoonlightCard(of: serverId)
            return
        }
        network.wifi.cancelApproval(serverId)
        if pairingTarget?.id == serverId {
            pairingTargetSource.setState(nil)
        }
    }

    func renameThisIPhone(_ serverId: String, to name: String) {
        device.setDeviceName(name)
        guard !ConnectionHub.isMoonlight(serverId), pairingAttempts[serverId]?.phase == .awaiting else { return }
        newCode(serverId)
    }
}

extension PairingCoordinator {
    func setMoonlightEmulatedType(slotId: String, _ type: Int?) {
        network.hub.setMoonlightEmulatedType(slotId: slotId, type)
        hooks.onRefreshRouting?()
    }

    func pairMoonlight(_ hostId: String) {
        guard let host = network.moonlight.hostFor(hostId) else { return }
        let moonlight = network.moonlight
        Task { @MainActor in _ = await moonlight.pairHost(host) }
    }

    func cancelMoonlightPairing(_ hostId: String) {
        network.moonlight.cancelPairing(hostId: hostId)
        clearMoonlightPin(of: hostId)
    }

    func newMoonlightCode(_ hostId: String) {
        cancelMoonlightPairing(hostId)
        pairMoonlight(hostId)
    }

    @discardableResult
    func addMoonlightHost(_ text: String) -> Bool {
        guard let address = moonlightAddress(from: text) else { return false }
        network.moonlight.addManualHost(address)
        return true
    }

    func scanMoonlightHosts() {
        network.moonlight.startDiscovery()
    }

    func leftMoonlightHosts() {
        let prompt = moonlightPin
        lastMoonlightEventSource.setState(nil)
        if let prompt {
            cancelMoonlightPairing(prompt.host.id)
        }
    }

    func quitMoonlightApp(_ hostId: String) {
        guard let host = network.moonlight.hostFor(hostId) else { return }
        network.moonlight.quitHostApp(host)
    }

    func disconnectMoonlightHost(_ hostId: String) {
        network.moonlight.disconnect(hostId: hostId, suppressAutoReconnect: true)
    }

    func forgetMoonlightHost(_ hostId: String) {
        hooks.onForgetMoonlightHost?(hostId)
        network.hub.forgetBindings(of: hostId)
        network.moonlight.forget(hostId: hostId)
        hooks.onRefreshRouting?()
    }

    func setMoonlightApp(_ hostId: String, appId: String, appName: String) {
        network.moonlight.rememberApp(hostId: hostId, appId: appId, appName: appName)
    }

    func pickMoonlightApp(_ hostId: String, appId: String) {
        let title = network.moonlight.hostApps[hostId]?.first { $0.id == appId }?.title ?? ""
        setMoonlightApp(hostId, appId: appId, appName: title)
    }

    func performMoonlight(_ action: MoonlightRowAction, hostId: String) {
        switch action {
        case .pair, .rePair: pairMoonlight(hostId)
        case .disconnect: disconnectMoonlightHost(hostId)
        case .reconnect, .startSession, .retry: network.moonlight.retrySessions(hostId: hostId)
        case .quitApp: quitMoonlightApp(hostId)
        }
    }

    private func handleMoonlight(_ event: MoonlightConnectionEvent) {
        lastMoonlightEventSource.setState(event)
        switch event {
        case let .pairingPinReady(host, pin):
            moonlightPinSource.setState(MoonlightPinPrompt(host: host, pin: pin))
            moonlightFailureSource.setState(nil)
        case let .paired(host):
            clearMoonlightPin(of: host.id)
            closeMoonlightCard(of: host.id)
            hooks.onMoonlightPaired?(host.id)
        case let .pairingFailed(host, reason):
            clearMoonlightPin(of: host.id)
            if moonlightPairingTargetId == host.id {
                moonlightFailureSource.setState(reason)
            }
        case .hostReplaced, .appAlreadyRunning, .rejoinRefused, .launchRefused, .setupFailed, .hostFull,
             .endedByHost, .appCloseRequested, .noHostAnswered, .noAppsAvailable, .appRemoved:
            break
        }
    }

    private func clearMoonlightPin(of hostId: String) {
        if moonlightPin?.host.id == hostId {
            moonlightPinSource.setState(nil)
        }
    }

    private func closeMoonlightCard(of hostId: String) {
        if moonlightPairingTargetId == hostId {
            moonlightTargetIdSource.setState(nil)
            moonlightFailureSource.setState(nil)
        }
    }

    private func resolvePairingServer(_ serverId: String) -> DiscoveredServer? {
        if let target = pairingTarget, target.id == serverId {
            return target
        }
        return network.wifi.knownServer(serverId)
    }

    private func closeCard(otherThan id: String) {
        if let open = pairingTarget, open.id != id {
            cancelPairing(open.id)
        }
        if let targetId = moonlightPairingTargetId, targetId != id {
            cancelPairing(targetId)
        }
    }
}

/// A typed Moonlight address, trimmed; nil when nothing is left.
package func moonlightAddress(from text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}
