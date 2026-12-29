// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// The sessions the accessory shows on every tab (S0–S8) and the M-7 union
/// wake-lock source: every live PC (satellite or Moonlight host), every PC
/// with pads bound being reached for, and every bound PC carrying a failure.
package extension AppModel {

    /// True while any live session has an active bound controller (`APP-EDGE-29`).
    var hasLiveBoundController: Bool {
        network.hub.connectionsWithoutLatency.contains { row in
            sessionIsUp(row.live) && activeBindings(row.boundSlotIds) > 0
        }
    }

    /// True whenever at least one live, reconnecting, or bound-failed session
    /// exists; reads structural connection state without observing 1 Hz RTT ticks
    /// so `ShellView`'s `TabView` root does not re-evaluate while scrolling.
    var hasLiveSession: Bool {
        let reachedFor = reaching.state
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

    /// Number of paired PCs or active sessions needing attention; omits RTT and
    /// clock reads so 1 Hz ticks never re-render tabs while scrolling.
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
                case .stoppedResponding, .failed:
                    attentionIds.insert(row.id)
                case .streaming, .reconnecting:
                    break
                }
            }
        }
        return attentionIds.count
    }

    /// True once the low-power idle countdown completes; tracks only the narrow
    /// completion boolean so per-second countdown ticks never invalidate the root.
    var lowPowerDue: Bool {
        lowPower.isDue
    }

    /// True whenever at least one live or bound session has stopped responding or failed;
    /// reads structural connection state without observing 1 Hz RTT ticks.
    var hasTroubledSession: Bool {
        network.hub.connectionsWithoutLatency.contains { row in
            let notice = noticeOf(row)
            guard sessionIsUp(row.live) || (notice != nil && !row.boundSlotIds.isEmpty) else { return false }
            return isSessionTroubled(sessionPhase(row.live, notice: notice))
        }
    }

    /// All live, reconnecting, and bound-failed sessions across every PC,
    /// sorted worst-first (problems before healthy), then highest active pads,
    /// then by name. Drives multi-PC `SessionBar` (`S2`–`S8`) and `PlayPill`.
    internal var liveSessions: [SessionFact] {
        buildLiveSessions(from: network.hub.connections)
    }

    /// Latency-free structural live sessions for `DishScene` idle-timer holding
    /// and `observeLowPower()` so 1 Hz RTT ticks never invalidate the scene or
    /// wake the low-power observer.
    var liveSessionsWithoutLatency: [SessionFact] {
        buildLiveSessions(from: network.hub.connectionsWithoutLatency)
    }

    private func buildLiveSessions(from rows: [ConnectionSummary]) -> [SessionFact] {
        let reachedFor = reaching.state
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

    /// Primary session summary: prefers a live session (most pads), else
    /// reconnecting, else failed. Note: `screenHeld` evaluates `liveSessions`
    /// (the union across ALL PCs), never this single summary alone (M-7).
    internal var sessionFact: SessionFact? {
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

    /// Whether `Open mouse` is enabled right now for this live connection:
    /// on Satellite v5 whenever mouse control is supported/available (even with
    /// 0 bound pads, P5); on v1–v4 only with at least 1 bound pad and mouse available.
    internal func canOpenMouseOn(_ row: ConnectionSummary) -> Bool {
        guard row.kind == .satellite, row.live == .connected, let conn = network.wifi.get(row.id),
              conn.hostMouseControl || conn.mouseControlGranted else { return false }
        if ProtocolConstants.settledSpeaksV5(conn.settledProtocolVersion) {
            return true
        }
        return !row.boundSlotIds.isEmpty
    }

    /// The bound slots whose controller is present: a pad iOS lists, or the
    /// on-screen controller while one of its screens is up. A binding is
    /// remembered while its pad is away; it holds nothing then.
    private func activeBindings(_ boundSlotIds: [String]) -> Int {
        let present = Set(pads.slots.map(\.id))
        let onScreenActive = playSource.state != nil
        return boundSlotIds.count(where: { present.contains($0) || ($0 == onScreenSlotId && onScreenActive) })
    }

    private func noticeOf(_ row: ConnectionSummary) -> ConnectionFailure? {
        attemptNotice(attemptNotices.state[row.id], live: row.live)
    }

    /// The accessory's Reconnect: a session that stopped answering closes
    /// and opens again; one that is down is reached for. A Moonlight host's
    /// session is reopened by its manager, which resumes the app it left.
    func reconnect() {
        guard let row = sessionConnection ?? failedLink?.row else { return }
        reconnectSession(row.id)
    }

    /// Per-PC Reconnect from the expanded multi-PC session accessory or play guard.
    func reconnectSession(_ id: String) {
        guard !ConnectionHub.isMoonlight(id) else { return network.moonlight.retrySessions(hostId: id) }
        reconnect(id)
    }

    /// Grouped Reconnect from the multi-PC session accessory (S4/S5/S8):
    /// reconnects every troubled or failed live PC in one tap.
    func reconnectAllFailed() {
        var retriedMoonlight = false
        for item in liveSessionsWithoutLatency where isSessionTroubled(item.phase) {
            if ConnectionHub.isMoonlight(item.id) {
                if !retriedMoonlight {
                    network.moonlight.retrySessions()
                    retriedMoonlight = true
                }
            } else {
                reconnect(item.id)
            }
        }
    }

    /// Gracefully disconnects every live or connecting session (used by `StopStreamingIntent`).
    @discardableResult
    func disconnectAllSessions() -> Int {
        var targets: [String] = []
        var seen: Set<String> = []
        for row in network.hub.connectionsWithoutLatency
            where sessionIsUp(row.live) || row.live == .connecting
        {
            if seen.insert(row.id).inserted {
                targets.append(row.id)
            }
        }
        for id in targets {
            disconnect(id)
        }
        return targets.count
    }

    /// The app left active focus (app switcher, lock screen, system sheet):
    /// flush neutral gamepad reports immediately (`APP-EDGE-05`), and pause
    /// continuous discovery and Local Network watch without closing live sessions yet.
    func enteredInactive() {
        isSceneActive = false
        pads.source.processor.zeroAndSendAll()
        localNetwork.pauseWatch()
        syncContinuousDiscovery()
    }

    /// The app is leaving the foreground: iOS will suspend it unless holding PC
    /// sound alone in the background (D-91). Flush neutral gamepad reports first
    /// (`APP-EDGE-05`), then stop any picture showing on this device immediately
    /// (`POST /api/screen {"video":"none"}` / `DELETE /api/screen/streams/{id}`
    /// ordered strictly BEFORE `DELETE /api/connections/{id}`); if sound alone
    /// is playing on one PC, that PC's 9876 session and 9880 media lane stay
    /// alive while every other session closes.
    func enteredBackground(onNetworkDone: (@MainActor () -> Void)? = nil) {
        isSceneActive = false
        pads.source.processor.zeroAndSendAll()
        localNetwork.pauseWatch()
        syncContinuousDiscovery()
        let keptSoundIds = screen.enteredBackground()
        network.wifi.closeSessionsForBackground(excluding: keptSoundIds, onComplete: onNetworkDone)
        network.moonlight.stopSessionsForBackground()
        controllerDb.pause()
    }

    /// Back in the foreground: continuous discovery resumes when permitted,
    /// resting satellites are reached for now, host sessions reopen, screen
    /// state refreshes, and controller check is armed for when it is due.
    func enteredForeground() {
        isSceneActive = true
        network.wifi.resumeInForeground()
        network.moonlight.resumeInForeground()
        screen.enteredForeground()
        controllerDb.resume()
        if localNetwork.status == .denied {
            localNetwork.resumeWatchIfDenied()
            if onboarding.state.localNetworkPrimed {
                localNetwork.scan()
            }
        }
        syncContinuousDiscovery()
    }

    private var sessionConnection: ConnectionSummary? {
        let up = network.hub.connections.filter { sessionIsUp($0.live) }
        return up.max { $0.boundSlotIds.count < $1.boundSlotIds.count }
    }

    /// The PC the person reached for that carries pads, while the pool
    /// reaches it; a silent retry is never one.
    private var reconnectingConnection: ConnectionSummary? {
        let reachedFor = reaching.state
        let reached = network.hub.connectionsWithoutLatency.filter {
            reachedFor.contains($0.id) && $0.live == .connecting && !$0.boundSlotIds.isEmpty
        }
        return reached.max { $0.boundSlotIds.count < $1.boundSlotIds.count }
    }

    /// A PC with pads bound whose rows carry a failure.
    private struct FailedLink {
        let row: ConnectionSummary
        let failure: ConnectionFailure
    }

    /// The PC with the most pads bound whose last attempt failed: the
    /// accessory carries the failure to every tab, with Reconnect.
    private var failedLink: FailedLink? {
        let failed = network.hub.connectionsWithoutLatency.compactMap { row in
            noticeOf(row).map { FailedLink(row: row, failure: $0) }
        }
        let carrying = failed.filter { !$0.row.boundSlotIds.isEmpty }
        return carrying.max { $0.row.boundSlotIds.count < $1.row.boundSlotIds.count }
    }
}

private func isSessionTroubled(_ phase: SessionPhase) -> Bool {
    switch phase {
    case .stoppedResponding, .failed: true
    case .streaming, .reconnecting: false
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

/// A live link streams; one whose acks falter has stopped responding, or
/// failed for the reason its rows carry.
func sessionPhase(_ live: LinkState, notice: ConnectionFailure? = nil) -> SessionPhase {
    switch live {
    case .unstable: notice.map(SessionPhase.failed) ?? .stoppedResponding
    case .connected, .stale, .saved, .ready, .connecting: .streaming
    }
}
