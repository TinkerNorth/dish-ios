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
