// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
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

/// Pairing a satellite, both paths at once as the desktops' pairing sheet
/// runs them: the operator request is filed with a fresh client PIN the
/// moment the card opens, and the typed PIN stays usable beside it;
/// whichever lands first opens the session and stops the other.
package extension AppModel {

    /// Each satellite's pairing as the card shows it.
    var pairingAttempts: [String: PairingAttempt] {
        network.wifi.pairingAttempts.state
    }

    /// The card to draw, or nil when none is open or its attempt ended (a
    /// session took over, or it was cancelled).
    var openPairing: OpenPairing? {
        guard let server = pairingTarget, let attempt = pairingAttempts[server.id] else { return nil }
        return OpenPairing(server: server, attempt: attempt, requestTimeoutMs: network.wifi.approvalPolling.timeoutMs)
    }

    /// The Moonlight pairing card when `PairSheet` is open for a Moonlight host.
    var openMoonlightPairing: OpenMoonlightPairing? {
        guard let targetId = moonlightPairingTargetId, let host = network.moonlight.hostFor(targetId) else { return nil }
        let pin = moonlightPin?.host.id == targetId ? moonlightPin?.pin : nil
        return OpenMoonlightPairing(
            host: host,
            pin: pin,
            inFlight: network.moonlight.pairingInFlight.contains(targetId),
            failure: moonlightPairingFailure
        )
    }

    /// Active pairing sheet identifier observed by `ShellView` for both Satellite and Moonlight.
    var activePairingSheetId: String? {
        openPairing?.server.id ?? moonlightPairingTargetId
    }

    /// A row's Pair: the card opens and an operator request (or Moonlight PIN exchange) is filed.
    func beginPairing(serverId: String) {
        if ConnectionHub.isMoonlight(serverId) {
            closeCard(otherThan: serverId)
            moonlightPairingFailure = nil
            moonlightPairingTargetId = serverId
            pairMoonlight(serverId)
            return
        }
        guard let server = network.wifi.knownServer(serverId) else { return }
        beginPairing(server)
    }

    internal func beginPairing(_ server: DiscoveredServer) {
        if pendingCustomSatelliteId == server.id {
            pendingCustomSatelliteId = nil
            customSatelliteCompleted = false
        }
        closeCard(otherThan: server.id)
        network.wifi.pairWithClientPin(server, clientPin: PairingClient.generateClientPin())
        pairingTarget = server
    }

    /// The PIN the satellite shows, typed into the card.
    func submitPin(_ serverId: String, pin: String) {
        guard !ConnectionHub.isMoonlight(serverId) else { return }
        guard let server = network.wifi.knownServer(serverId) else { return }
        network.wifi.pairWithPin(server, pin: pin)
    }

    /// After a decline or an expiry: the old request stops and a new code is filed.
    func newCode(_ serverId: String) {
        if ConnectionHub.isMoonlight(serverId) {
            moonlightPairingFailure = nil
            newMoonlightCode(serverId)
            return
        }
        network.wifi.cancelApproval(serverId)
        beginPairing(serverId: serverId)
    }

    /// The card closed: no poll and no typed PIN outlive it.
    func cancelPairing(_ serverId: String) {
        if pendingSetupCustomConnectionId == serverId {
            pendingSetupCustomConnectionId = nil
        }
        if ConnectionHub.isMoonlight(serverId) {
            cancelMoonlightPairing(serverId)
            if moonlightPairingTargetId == serverId {
                moonlightPairingTargetId = nil
                moonlightPairingFailure = nil
            }
            return
        }
        network.wifi.cancelApproval(serverId)
        if pairingTarget?.id == serverId {
            pairingTarget = nil
        }
    }

    /// Rename this iPhone on the card: the satellite shows the new name, so
    /// a request it already holds is filed again under it.
    func renameThisIPhone(_ serverId: String, to name: String) {
        setDeviceName(name)
        guard !ConnectionHub.isMoonlight(serverId), pairingAttempts[serverId]?.phase == .awaiting else { return }
        newCode(serverId)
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
