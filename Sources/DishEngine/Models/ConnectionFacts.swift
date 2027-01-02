// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Narrow per-PC power & dual-protocol capabilities bundle for detail pages.
package struct PcPowerFacts: Equatable {
    package let hasLearnedMac: Bool
    package let wakePhase: PcWakePhase
    package let hasDualProtocolPeer: Bool

    package var isWaking: Bool {
        wakePhase.isWaking
    }

    package var isStillWaiting: Bool {
        wakePhase.isStillWaiting
    }

    package var isTimedOut: Bool {
        wakePhase.isTimedOut
    }

    package init(
        hasLearnedMac: Bool = false,
        wakePhase: PcWakePhase = .idle,
        hasDualProtocolPeer: Bool = false
    ) {
        self.hasLearnedMac = hasLearnedMac
        self.wakePhase = wakePhase
        self.hasDualProtocolPeer = hasDualProtocolPeer
    }

    package init(
        hasLearnedMac: Bool = false,
        isWaking: Bool,
        hasDualProtocolPeer: Bool = false
    ) {
        self.hasLearnedMac = hasLearnedMac
        wakePhase = isWaking ? .waking(stillWaiting: false) : .idle
        self.hasDualProtocolPeer = hasDualProtocolPeer
    }
}

/// Where a PC stands with this iPhone, every step of the way: being
/// reached for, up, faltering, resting, or waiting for a PIN.
package enum ConnectionState: Equatable {
    case online(latencyMs: Int, controllers: Int)
    /// Live, but the heartbeat acks falter: the PC has stopped responding.
    case unsteady(latencyMs: Int, controllers: Int)
    /// Being reached for right now.
    case connecting
    /// `lastSeen` is nil when the PC was never reached from this install.
    case offline(lastSeen: Date?)
    case needsPairing

    package var isOffline: Bool {
        if case .offline = self {
            return true
        }
        return false
    }
}

/// What a satellite can carry right now, from its capabilities probe:
/// motion while its motion backend is up, the return path while its
/// feedback is.
package struct SatelliteFeaturesFact: Equatable {
    package let motion: Bool
    package let rumble: Bool
    package let hapticAudio: Bool

    package init(motion: Bool, rumble: Bool, hapticAudio: Bool = false) {
        self.motion = motion
        self.rumble = rumble
        self.hapticAudio = hapticAudio
    }
}

/// A PC, paired or found on the network. Its kind is the fleet's
/// `ConnectionKind` from the link-tier ladder. A paired PC also carries
/// what its page shows: the controllers bound to it in the order of the
/// indices they hold, the satellite's version once probed, the protocol a
/// live session speaks, and what it can carry each way. `notice` is why the
/// last attempt the person made on it failed, carried until the next
/// attempt or until the PC is up.
package struct ConnectionFact: Equatable, Identifiable {
    package let id: String
    package let name: String
    package let address: String
    package let kind: ConnectionKind
    package let state: ConnectionState
    package let record: PairingRecord
    package let notice: ConnectionFailure?
    package let boundControllerIds: [String]
    /// Nil until the satellite was probed, and for one that reports none.
    package let satelliteVersion: String?
    /// Nil while no session is up.
    package let protocolVersion: Int?
    /// Nil until the satellite was probed.
    package let features: SatelliteFeaturesFact?
    /// Dynamic capacity reported by the receiver (up to 16 on Satellite, 4 on Moonlight).
    package let maxControllers: Int
    /// Privacy-isolated count of slots held by other clients (`elsewhere`).
    package let otherSlots: Int
    /// Protocol 5 / probe mouse control grant and deny reason.
    package let mouseControlGranted: Bool
    package let mouseControlDenyReason: String?
    /// Protocol compatibility state (`Update ready`, `Update needed`, `Update Dish`).
    package let protocolCompat: ProtocolCompat
    /// Seconds until next retry while connection lost; nil otherwise.
    package let retryingInSeconds: Int?
    /// Active virtual controller backend driver name (`hidmaestro`, `vigem`, `uinput`, `machid`).
    package let backendName: String?
    /// A missing driver or a closed bus with active controllers on this live Satellite.
    package let backendUnavailable: Bool
    /// True while a Moonlight host was taken over by another device (P28).
    package let takenOver: Bool
    package let ready: Bool
    /// Active Path B pairing code while waiting for operator approval on this PC.
    package let activePairingPin: String?
    /// Active or timed-out D-116 Wake-on-LAN phase for this PC.
    package let wakePhase: PcWakePhase
    /// True when Dish has learned a Wake-on-LAN MAC address for this PC.
    package let hasLearnedMac: Bool

    package init(
        id: String,
        name: String,
        address: String,
        kind: ConnectionKind,
        state: ConnectionState,
        record: PairingRecord = .paired,
        notice: ConnectionFailure? = nil,
        boundControllerIds: [String] = [],
        satelliteVersion: String? = nil,
        protocolVersion: Int? = nil,
        features: SatelliteFeaturesFact? = nil,
        maxControllers: Int? = nil,
        otherSlots: Int = 0,
        mouseControlGranted: Bool = false,
        mouseControlDenyReason: String? = nil,
        protocolCompat: ProtocolCompat = .unknown,
        retryingInSeconds: Int? = nil,
        backendName: String? = nil,
        backendUnavailable: Bool = false,
        takenOver: Bool = false,
        ready: Bool = false,
        activePairingPin: String? = nil,
        wakePhase: PcWakePhase = .idle,
        hasLearnedMac: Bool = false
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.kind = kind
        self.state = state
        self.record = record
        self.notice = notice
        self.boundControllerIds = boundControllerIds
        self.satelliteVersion = satelliteVersion
        self.protocolVersion = protocolVersion
        self.features = features
        let defaultMax = kind == .moonlight ? SatelliteSlots.maxPerMoonlight : SatelliteSlots.maxPerSatellite
        self.maxControllers = maxControllers ?? defaultMax
        self.otherSlots = max(0, otherSlots)
        self.mouseControlGranted = mouseControlGranted
        self.mouseControlDenyReason = mouseControlDenyReason
        self.protocolCompat = protocolCompat
        self.retryingInSeconds = retryingInSeconds
        self.backendName = backendName
        self.backendUnavailable = backendUnavailable
        self.takenOver = takenOver
        self.ready = ready
        self.activePairingPin = activePairingPin
        self.wakePhase = wakePhase
        self.hasLearnedMac = hasLearnedMac
    }

    /// True when Open mouse is available on this connection: Satellite online,
    /// not denied by host, and either Protocol v5 (zero-pad MSG_POINTER 0x0016)
    /// or v1–v4 with at least one bound controller.
    package var canOpenMouse: Bool {
        guard kind == .satellite, case .online = state, mouseControlDenyReason == nil else { return false }
        let speaksV5 = protocolVersion.map(ProtocolConstants.settledSpeaksV5) ?? false
        if speaksV5 {
            return mouseControlGranted
        }
        return !boundControllerIds.isEmpty && mouseControlGranted
    }
}

/// The one bind the apply follows: which controller on which PC, and where
/// it stands. Nil in the facts while no bind is in flight or just ended.
package struct ApplyFact: Equatable {
    package let slotId: String
    package let connectionId: String
    package let progress: ApplyProgress

    package init(slotId: String, connectionId: String, progress: ApplyProgress) {
        self.slotId = slotId
        self.connectionId = connectionId
        self.progress = progress
    }
}

/// Whether the PC a session streams to is still answering, or is being
/// reached for again at the person's asking.
package enum SessionPhase: Equatable {
    case streaming
    case stoppedResponding
    /// No session is up; the PC the person reached for, with pads bound to
    /// it, is being connected to.
    case reconnecting
    /// The PC with pads bound to it cannot be used, and the rows say why;
    /// Reconnect tries again.
    case failed(ConnectionFailure)
}

/// The live link the session accessory shows on every tab, or the one
/// being brought back.
package struct SessionFact: Equatable, Identifiable {
    /// The PC's connection id; empty in a fixture that names none.
    package let id: String
    package let pcName: String
    package let pads: Int
    /// The bound pads that are present: a pad iOS lists, or the on-screen
    /// controller while its screen is up. These hold the screen on.
    package let active: Int
    /// Nil until the first round trip is measured, and while reconnecting.
    package let latencyMs: Int?
    package let phase: SessionPhase
    /// Whether `Open mouse` can open right now on this live PC (v5 zero-pad or v1-v4 bound).
    package let canOpenMouse: Bool

    /// `active` is every bound pad unless said otherwise.
    package init(
        id: String = "",
        pcName: String,
        pads: Int,
        active: Int? = nil,
        latencyMs: Int?,
        phase: SessionPhase,
        canOpenMouse: Bool = false
    ) {
        self.id = id
        self.pcName = pcName
        self.pads = pads
        self.active = active ?? pads
        self.latencyMs = latencyMs
        self.phase = phase
        self.canOpenMouse = canOpenMouse
    }
}

/// The PC the person typed by its address this run: whether the pool is
/// reaching for it now, and why the attempt failed when it did.
package struct AddedByAddressFact: Equatable {
    package let id: String
    package let reaching: Bool
    package let failure: ConnectionFailure?
    package let completed: Bool

    package init(id: String, reaching: Bool, failure: ConnectionFailure?, completed: Bool = false) {
        self.id = id
        self.reaching = reaching
        self.failure = failure
        self.completed = completed
    }
}

/// The Moonlight host typed into the unified `Custom connection` sheet.
package struct AddedMoonlightByAddressFact: Equatable {
    package let hostId: String?
    package let address: String
    package let connecting: Bool
    package let notAnswered: Bool
    package let completed: Bool

    package init(hostId: String? = nil, address: String, connecting: Bool, notAnswered: Bool, completed: Bool = false) {
        self.hostId = hostId
        self.address = address
        self.connecting = connecting
        self.notAnswered = notAnswered
        self.completed = completed
    }
}

/// A failure the last attempt left, shown while the PC is neither up with
/// its acks flowing nor being reached for again; a session that falters
/// shows the failure that explains it.
package func attemptNotice(_ failure: ConnectionFailure?, live: LinkState) -> ConnectionFailure? {
    switch live {
    case .connected, .connecting: nil
    case .unstable, .found, .stale, .saved, .ready: failure
    }
}

/// Prefill fields for editing an existing connection's saved host and ports.
package struct ConnectionAddressInfo: Equatable {
    package let kind: ConnectionKind
    package let address: String
    package let udpPort: String

    package init(kind: ConnectionKind, address: String, udpPort: String) {
        self.kind = kind
        self.address = address
        self.udpPort = udpPort
    }
}
