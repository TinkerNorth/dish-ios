// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Pure `@MainActor` session projector building `SessionFacts`, live session
/// lists (with and without 1 Hz RTT latency), badge counts, and troubled flags.
@MainActor
struct LiveSessionProjector {
    let network: NetworkStack
    let pads: ControllerStack
    let connections: ConnectionsCoordinator
    let lowPower: LowPowerWatch
    let dimDrift: DimDriftWatch
    let isPlayScreenActive: @MainActor () -> Bool

    var hasLiveBoundController: Bool {
        network.hub.connectionsWithoutLatency.contains { row in
            sessionIsUp(row.live) && activeBindings(row.boundSlotIds) > 0
        }
    }

    var hasLiveSession: Bool {
        let reachedFor = connections.reaching.state
        return network.hub.connectionsWithoutLatency.contains { row in
            if sessionIsUp(row.live) {
                return true
            }
            if reachedFor.contains(row.id), row.live == .connecting, !row.boundSlotIds.isEmpty {
                return true
            }
            return noticeOf(row) != nil && !row.boundSlotIds.isEmpty
        }
    }

    var connectionsBadgeCount: Int {
        let rememberedWifi = Set(network.wifi.remembered().map(\.id))
        let rememberedMoonlight = Set(network.moonlight.rememberedHosts.filter(\.paired).map(\.id))
        let allowed = rememberedWifi.union(rememberedMoonlight)
        var attentionIds: Set<String> = []
        for row in network.hub.connectionsWithoutLatency {
            let notice = noticeOf(row)
            if allowed.contains(row.id), row.live == .stale || row.live == .unstable || notice != nil {
                attentionIds.insert(row.id)
            }
            if sessionIsUp(row.live) || (notice != nil && !row.boundSlotIds.isEmpty) {
                switch sessionPhase(row.live, notice: notice) {
                case .stoppedResponding, .failed: attentionIds.insert(row.id)
                case .streaming, .reconnecting: break
                }
            }
        }
        return attentionIds.count
    }

    var hasTroubledSession: Bool {
        network.hub.connectionsWithoutLatency.contains { row in
            let notice = noticeOf(row)
            guard sessionIsUp(row.live) || (notice != nil && !row.boundSlotIds.isEmpty) else { return false }
            return isSessionTroubled(sessionPhase(row.live, notice: notice))
        }
    }

    var sessionFacts: SessionFacts {
        SessionFacts(session: sessionFact, sessions: liveSessions, lowPower: lowPower.state, dimDrift: dimDrift.state)
    }

    var liveSessions: [SessionFact] {
        buildLiveSessions(from: network.hub.connections)
    }

    var liveSessionsWithoutLatency: [SessionFact] {
        buildLiveSessions(from: network.hub.connectionsWithoutLatency)
    }

    var primaryReconnectTargetId: String? {
        (sessionConnection ?? failedLink?.row)?.id
    }

    private func buildLiveSessions(from rows: [ConnectionSummary]) -> [SessionFact] {
        let reachedFor = connections.reaching.state
        var items: [SessionFact] = []
        for row in rows {
            if sessionIsUp(row.live) {
                items.append(SessionFact(
                    id: row.id,
                    pcName: row.name,
                    pads: row.boundSlotIds.count,
                    active: activeBindings(row.boundSlotIds),
                    latencyMs: row.latencyMs.map(wholeMilliseconds),
                    phase: sessionPhase(row.live, notice: noticeOf(row)),
                    canOpenMouse: canOpenMouseOn(row)
                ))
            } else if reachedFor.contains(row.id), row.live == .connecting, !row.boundSlotIds.isEmpty {
                items.append(SessionFact(
                    id: row.id,
                    pcName: row.name,
                    pads: row.boundSlotIds.count,
                    active: activeBindings(row.boundSlotIds),
                    latencyMs: nil,
                    phase: .reconnecting,
                    canOpenMouse: false
                ))
            } else if let failure = noticeOf(row), !row.boundSlotIds.isEmpty {
                items.append(SessionFact(
                    id: row.id,
                    pcName: row.name,
                    pads: row.boundSlotIds.count,
                    active: activeBindings(row.boundSlotIds),
                    latencyMs: nil,
                    phase: .failed(failure),
                    canOpenMouse: false
                ))
            }
        }
        return items.sorted(by: sessionSortOrder)
    }

    private var sessionFact: SessionFact? {
        if let row = sessionConnection {
            return SessionFact(
                id: row.id,
                pcName: row.name,
                pads: row.boundSlotIds.count,
                active: activeBindings(row.boundSlotIds),
                latencyMs: row.latencyMs.map(wholeMilliseconds),
                phase: sessionPhase(row.live, notice: noticeOf(row)),
                canOpenMouse: canOpenMouseOn(row)
            )
        }
        if let row = reconnectingConnection {
            return SessionFact(
                id: row.id,
                pcName: row.name,
                pads: row.boundSlotIds.count,
                active: activeBindings(row.boundSlotIds),
                latencyMs: nil,
                phase: .reconnecting,
                canOpenMouse: false
            )
        }
        guard let failed = failedLink else { return nil }
        return SessionFact(
            id: failed.row.id,
            pcName: failed.row.name,
            pads: failed.row.boundSlotIds.count,
            active: activeBindings(failed.row.boundSlotIds),
            latencyMs: nil,
            phase: .failed(failed.failure),
            canOpenMouse: false
        )
    }

    private func canOpenMouseOn(_ row: ConnectionSummary) -> Bool {
        guard row.kind == .satellite, row.live == .connected, let conn = network.wifi.get(row.id),
              conn.hostMouseControl || conn.mouseControlGranted else { return false }
        if ProtocolConstants.settledSpeaksV5(conn.settledProtocolVersion) {
            return true
        }
        return !row.boundSlotIds.isEmpty
    }

    private func activeBindings(_ boundSlotIds: [String]) -> Int {
        let present = Set(pads.slots.map(\.id))
        let onScreenActive = isPlayScreenActive()
        return boundSlotIds.count(where: { present.contains($0) || ($0 == onScreenSlotId && onScreenActive) })
    }

    private func noticeOf(_ row: ConnectionSummary) -> ConnectionFailure? {
        attemptNotice(connections.attemptNotices.state[row.id], live: row.live)
    }

    private var sessionConnection: ConnectionSummary? {
        network.hub.connections.filter { sessionIsUp($0.live) }.max { $0.boundSlotIds.count < $1.boundSlotIds.count }
    }

    private var reconnectingConnection: ConnectionSummary? {
        let reachedFor = connections.reaching.state
        return network.hub.connectionsWithoutLatency
            .filter { reachedFor.contains($0.id) && $0.live == .connecting && !$0.boundSlotIds.isEmpty }
            .max { $0.boundSlotIds.count < $1.boundSlotIds.count }
    }

    private struct FailedLink {
        let row: ConnectionSummary
        let failure: ConnectionFailure
    }

    private var failedLink: FailedLink? {
        network.hub.connectionsWithoutLatency
            .compactMap { row in noticeOf(row).map { FailedLink(row: row, failure: $0) } }
            .filter { !$0.row.boundSlotIds.isEmpty }
            .max { $0.row.boundSlotIds.count < $1.row.boundSlotIds.count }
    }
}

func isSessionTroubled(_ phase: SessionPhase) -> Bool {
    switch phase {
    case .stoppedResponding, .failed: true
    case .streaming, .reconnecting: false
    }
}

func applyEndedFailed(_ progress: ApplyProgress) -> Bool {
    if case .failed = progress {
        return true
    }
    return false
}

func sessionIsUp(_ live: LinkState?) -> Bool {
    live == .connected || live == .unstable
}

func linkHealth(_ live: LinkState) -> LinkHealth {
    switch live {
    case .connected: .online
    case .connecting: .connecting
    case .unstable, .stale, .saved, .ready: .lost
    }
}

private func sessionSortRank(_ phase: SessionPhase) -> Int {
    switch phase {
    case .failed: 0
    case .stoppedResponding: 1
    case .reconnecting: 2
    case .streaming: 3
    }
}

private func sessionSortOrder(_ lhs: SessionFact, _ rhs: SessionFact) -> Bool {
    let leftRank = sessionSortRank(lhs.phase)
    let rightRank = sessionSortRank(rhs.phase)
    if leftRank != rightRank {
        return leftRank < rightRank
    }
    if lhs.active != rhs.active {
        return lhs.active > rhs.active
    }
    return (lhs.pcName, lhs.id) < (rhs.pcName, rhs.id)
}

func sessionPhase(_ live: LinkState, notice: ConnectionFailure? = nil) -> SessionPhase {
    switch live {
    case .unstable: notice.map(SessionPhase.failed) ?? .stoppedResponding
    case .connected, .stale, .saved, .ready, .connecting: .streaming
    }
}
