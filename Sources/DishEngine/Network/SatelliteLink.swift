// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Observation

/// What is missing between this device and a remembered satellite. Nothing is
/// recorded for a satellite that holds a key; keys are checked when connecting.
package enum PairingGap: Equatable, Sendable {
    /// The PC turned this device away: `NOT_PAIRED`, `BAD_PROOF`, or a session
    /// closed as `unpaired`.
    case refused
    /// This device holds no key for the PC and the PC never refused it.
    /// `answered` is true when a direct reach proved it is online without mDNS.
    case noKey(answered: Bool)

    package var record: PairingRecord {
        switch self {
        case .refused: .refused
        case .noKey: .unpaired
        }
    }
}

/// The single pure link verdict for any remembered PC (Satellite or Moonlight):
/// the UI chip (`live`) and the persisted trust record (`record`) that governs
/// section placement and Play-card wake eligibility.
package struct HostLinkVerdict: Equatable, Sendable {
    package let live: LinkState
    package let record: PairingRecord

    package init(live: LinkState, record: PairingRecord) {
        self.live = live
        self.record = record
    }
}

/// Pure owner of a PC's link state across both Satellite and Moonlight protocols.
package enum HostLinkState {
    /// How a remembered satellite stands from its session, pairing gap, and scan presence.
    package static func satellite(session: SessionState?, gap: PairingGap?, discovered: Bool) -> HostLinkVerdict {
        let record = gap?.record ?? .paired
        switch session {
        case .live: return HostLinkVerdict(live: .connected, record: record)
        case .linking: return HostLinkVerdict(live: .connecting, record: record)
        case .faltering, .stale: return HostLinkVerdict(live: .unstable, record: record)
        case .idle, nil: break
        }
        switch gap {
        case .refused: return HostLinkVerdict(live: .stale, record: .refused)
        case let .noKey(answered): return HostLinkVerdict(live: discovered || answered ? .found : .saved, record: .unpaired)
        case nil: return HostLinkVerdict(live: discovered ? .ready : .saved, record: .paired)
        }
    }

    /// How a remembered Moonlight host stands from its session phase, persisted
    /// pairing/refusal flags, verification, and discovery.
    package static func moonlight(
        phase: MoonlightSessionPhase,
        paired: Bool,
        refused: Bool = false,
        verified: Bool,
        discovered: Bool
    ) -> HostLinkVerdict {
        let restingRecord: PairingRecord = refused ? .refused : (paired ? .paired : .unpaired)
        switch phase {
        case .streaming:
            return HostLinkVerdict(live: .connected, record: .paired)
        case .checkingInfo, .launching, .rtsp, .controlConnecting:
            return HostLinkVerdict(live: .connecting, record: restingRecord)
        case .failed(.dropped):
            return HostLinkVerdict(live: .unstable, record: .paired)
        case .failed(.trustLost), .failed(.hostReplaced):
            return HostLinkVerdict(live: .stale, record: .refused)
        case .failed(.notPaired):
            return HostLinkVerdict(live: .found, record: .unpaired)
        case .idle, .failed:
            break
        }
        if refused {
            return HostLinkVerdict(live: .stale, record: .refused)
        }
        guard discovered || verified else {
            return HostLinkVerdict(live: .saved, record: restingRecord)
        }
        return HostLinkVerdict(live: paired ? .ready : .found, record: restingRecord)
    }
}

/// Observable holder for per-satellite pairing gaps (`X-11`), merging persisted
/// refusals from `ConnectionStore` over in-memory `.noKey` observations.
@MainActor
@Observable
final class SatellitePairingGaps {
    private(set) var live: [String: PairingGap] = [:]
    private(set) var persistedRefusals: Set<String>
    @ObservationIgnored private let store: ConnectionStore
    @ObservationIgnored private var lastAdoptedIds: Set<String> = []

    init(store: ConnectionStore, remembered: [RememberedWifi] = [], confirmedKeyIds: Set<String>? = nil) {
        self.store = store
        persistedRefusals = store.refusals
        reconcileKeys(for: remembered, confirmedKeyIds: confirmedKeyIds)
    }

    var all: [String: PairingGap] {
        persistedRefusals.reduce(into: live) { $0[$1] = .refused }
    }

    func refreshPersisted(for remembered: [RememberedWifi]) {
        let stored = store.refusals
        if stored != persistedRefusals {
            persistedRefusals = stored
        }
        reconcileKeys(for: remembered)
    }

    /// Seeds `.noKey(answered: false)` for remembered Satellites confirmed to
    /// hold no key in `KeyStore`, clears stale `.noKey` markers once a key is
    /// stored, and leaves everything untouched when `KeyStore` cannot list keys.
    func reconcileKeys(for remembered: [RememberedWifi], confirmedKeyIds: Set<String>? = nil) {
        guard let keyIds = confirmedKeyIds ?? store.confirmedPairingKeyIds() else { return }
        let rememberedIds = Set(remembered.map(\.id))
        for id in rememberedIds {
            if persistedRefusals.contains(id) || keyIds.contains(id) {
                if live[id] != nil {
                    live.removeValue(forKey: id)
                }
            } else if live[id] == nil {
                live[id] = .noKey(answered: false)
            }
        }
        for id in Array(live.keys) where !rememberedIds.contains(id) {
            live.removeValue(forKey: id)
        }
    }

    func note(_ gap: PairingGap, for id: String) {
        let known = all[id]
        guard known != gap, known != .refused else { return }
        if gap == .refused {
            live.removeValue(forKey: id)
            store.noteRefusal(of: id)
            persistedRefusals = store.refusals
        } else {
            live[id] = gap
        }
    }

    func clear(_ id: String) {
        store.clearRefusal(of: id)
        if persistedRefusals.contains(id) {
            persistedRefusals.remove(id)
        }
        if live[id] != nil {
            live.removeValue(forKey: id)
        }
    }

    func migrate(from oldId: String, to newId: String) {
        if let gap = live.removeValue(forKey: oldId) {
            live[newId] = gap
        }
        persistedRefusals = store.refusals
    }

    func reconcileDiscovered(_ discoveredIds: Set<String>) {
        let lost = lastAdoptedIds.subtracting(discoveredIds)
        lastAdoptedIds = discoveredIds
        for id in lost where live[id] == .noKey(answered: true) {
            live[id] = .noKey(answered: false)
        }
    }
}
