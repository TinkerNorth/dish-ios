// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator owning the pairing cards: a
/// satellite's Path A / Path B sheet and a Moonlight host's PIN, from the
/// card opening to its code, its cancel and its end.
@MainActor
package final class PairingCoordinator {
    private let pairingTargetSource = StateSource<DiscoveredServer?>(initial: nil)
    private let moonlightTargetIdSource = StateSource<String?>(initial: nil)
    private let moonlightFailureSource = StateSource<MoonlightPairingFailure?>(initial: nil)
    private let moonlightPinSource = StateSource<MoonlightPinPrompt?>(initial: nil)

    private let network: NetworkStack
    private let device: DevicePreferenceStore
    private var pendingRelayPin: String?
    private var hooks = Hooks()

    struct Hooks {
        var onMoonlightPaired: (@MainActor (String) -> Void)?
        var onSatellitePairingStarted: (@MainActor (String) -> Void)?
        var onPairingCancelled: (@MainActor (String) -> Void)?
    }

    package init(network: NetworkStack, device: DevicePreferenceStore) {
        self.network = network
        self.device = device
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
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

    /// What a Moonlight host said about a pairing; its other events are not
    /// a card's business.
    func handleMoonlight(_ event: MoonlightConnectionEvent) {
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
