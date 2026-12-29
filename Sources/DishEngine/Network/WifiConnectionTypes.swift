// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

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

/// Negotiated protocol version and backend availability state for a `WifiConnection`.
struct WifiProtocolState: Equatable {
    var compat: ProtocolCompat = .unknown
    var probedBackendAvailable: Bool?
    var backendApplyUnavailable = false
    var settledVersion = ProtocolConstants.protocolVersionMin
    var offeredVersion = ProtocolConstants.protocolVersion
}

/// Host feature grants and server screen/sound capability snapshots for a `WifiConnection`.
struct WifiSessionGrants: Equatable {
    var mouseControlGranted = false
    var mouseControlDenyReason: String?
    var screenGranted = false
    var screenDenyReason: String?
    var hostScreenPresent = false
    var hostScreenSupported = false
    var hostSoundSupported = false
    var hostScreenCapabilities = ServerHostScreenCapabilities()
    var hostSoundCapabilities = ServerHostSoundCapabilities()
    var sessionPointerActive = false
}

/// Observable link-health flags derived from heartbeat acks and close-notify packets.
struct WifiSessionHealth: Equatable {
    var hasReached = false
    var otherSlots = 0
    var pointerRefused = false
    var activeBusClosed = false
    var lastCloseReason: CloseReason?
}

/// Non-observable runtime bookkeeping, sync state, and callbacks owned by `WifiConnection`.
struct WifiConnectionRuntime {
    var latencySamples = 0
    var sessionRevision: UInt64 = 0
    var lastScreenEpoch: UInt32 = 0
    var lastHeartbeatAck: HeartbeatAck?
    var lastAppliedEpoch = -1
    var reconcileInFlight = false
    var pendingIndices: Set<Int> = []
    var syncingIndices: [Int: UInt64] = [:]
    var slotSyncRevision: UInt64 = 0
    var onTopologyChanged: (@MainActor () -> Void)?
    var onRekeyNeeded: (@MainActor () -> Void)?
    var onSessionClose: (@MainActor (CloseReason) -> Void)?
    var onClientChanged: (@MainActor () -> Void)?
    var onScreenStateNotice: (@MainActor (UInt32) -> Void)?
    var feedbackRoutes: FeedbackRoutes?
    var hooks = SessionHooks()
    var aliveTask: Task<Void, Never>?
    var rekeyRequested = false
}
