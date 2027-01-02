// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Public wake lifecycle phase for one paired PC (`D-116`, `X-14`).
package enum PcWakePhase: Equatable, Sendable {
    case idle
    case waking(stillWaiting: Bool)
    case timedOut

    package var isWaking: Bool {
        if case .waking = self {
            return true
        }
        return false
    }

    package var isStillWaiting: Bool {
        if case .waking(stillWaiting: true) = self {
            return true
        }
        return false
    }

    package var isTimedOut: Bool {
        self == .timedOut
    }
}

/// Active Wake-on-LAN attempt state tracked per PC with a monotonic attempt token
/// so cancelling and immediately re-waking can never collide with stale callbacks.
package struct PcWakeAttempt: Equatable, Sendable {
    package let attemptToken: UInt64
    package let macAddress: String
    package let lastKnownIp: String?
    package let startedAt: TimeInterval
    package var elapsedSeconds: TimeInterval
    package var queuedAppId: String?
    package var tickCount: Int

    package var stillWaiting: Bool {
        elapsedSeconds >= WakeSessionMachine.stillWaitingThresholdSeconds
    }

    package init(
        attemptToken: UInt64,
        macAddress: String,
        lastKnownIp: String?,
        startedAt: TimeInterval,
        elapsedSeconds: TimeInterval = 0,
        queuedAppId: String? = nil,
        tickCount: Int = 0
    ) {
        self.attemptToken = attemptToken
        self.macAddress = macAddress
        self.lastKnownIp = lastKnownIp
        self.startedAt = startedAt
        self.elapsedSeconds = elapsedSeconds
        self.queuedAppId = queuedAppId
        self.tickCount = tickCount
    }
}

/// Pure side effects emitted by `WakeSessionMachine`.
package enum WakeSessionEffect: Equatable, Sendable {
    case sendMagicPacket(pcId: String, macAddress: String, lastKnownIp: String?, attemptToken: UInt64)
    case pollHost(pcId: String, attemptToken: UInt64)
    case hostAwoke(pcId: String, queuedAppId: String?, attemptToken: UInt64)
    case startTicker
    case stopTicker
}

/// Pure `D-116` Wake-on-LAN state machine:
/// - `90 s` cancellable wait window (`1 Hz` poll, magic packet resend every `5 s`)
/// - Transitions to `"Still waiting for the PC"` at `15 s`
/// - Monotonic `attemptToken` isolates cancel-then-immediate-rewake races
/// - At `90 s`, enters `.timedOut` and drops any expired `queuedAppId`
/// - Late online answer clears `.timedOut` WITHOUT auto-launching an expired game.
package struct WakeSessionMachine: Equatable, Sendable {
    package static let timeoutSeconds: TimeInterval = 90
    package static let stillWaitingThresholdSeconds: TimeInterval = 15
    package static let resendIntervalTicks = 5
    package static let pollIntervalSeconds: TimeInterval = 1

    private var nextToken: UInt64 = 0
    private var active: [String: PcWakeAttempt] = [:]
    private var timedOutIds: Set<String> = []

    package init() {}

    package var hasActiveWakes: Bool {
        !active.isEmpty
    }

    package var wakingPcIds: Set<String> {
        Set(active.keys)
    }

    package var timedOutPcIds: Set<String> {
        timedOutIds
    }

    package var trackedPcIds: Set<String> {
        wakingPcIds.union(timedOutIds)
    }

    package var wakeStates: [String: PcWakePhase] {
        var result: [String: PcWakePhase] = [:]
        for id in timedOutIds {
            result[id] = .timedOut
        }
        for (id, attempt) in active {
            result[id] = .waking(stillWaiting: attempt.stillWaiting)
        }
        return result
    }

    package func phase(for pcId: String) -> PcWakePhase {
        if let attempt = active[pcId] {
            return .waking(stillWaiting: attempt.stillWaiting)
        }
        return timedOutIds.contains(pcId) ? .timedOut : .idle
    }

    package func currentToken(for pcId: String) -> UInt64? {
        active[pcId]?.attemptToken
    }

    @discardableResult
    package mutating func start(
        pcId: String,
        macAddress: String,
        lastKnownIp: String?,
        queuedAppId: String? = nil,
        now: TimeInterval
    ) -> [WakeSessionEffect] {
        let wasEmpty = active.isEmpty
        nextToken &+= 1
        let token = nextToken
        timedOutIds.remove(pcId)
        active[pcId] = PcWakeAttempt(
            attemptToken: token,
            macAddress: macAddress,
            lastKnownIp: lastKnownIp,
            startedAt: now,
            elapsedSeconds: 0,
            queuedAppId: queuedAppId,
            tickCount: 0
        )
        var effects: [WakeSessionEffect] = [
            .sendMagicPacket(pcId: pcId, macAddress: macAddress, lastKnownIp: lastKnownIp, attemptToken: token),
            .pollHost(pcId: pcId, attemptToken: token)
        ]
        if wasEmpty {
            effects.append(.startTicker)
        }
        return effects
    }

    @discardableResult
    package mutating func cancel(pcId: String) -> [WakeSessionEffect] {
        let removedActive = active.removeValue(forKey: pcId) != nil
        timedOutIds.remove(pcId)
        if removedActive, active.isEmpty {
            return [.stopTicker]
        }
        return []
    }

    @discardableResult
    package mutating func tick(now: TimeInterval) -> [WakeSessionEffect] {
        guard !active.isEmpty else { return [] }
        var effects: [WakeSessionEffect] = []
        for pcId in active.keys.sorted() {
            guard var attempt = active[pcId] else { continue }
            let elapsed = max(0, now - attempt.startedAt)
            if elapsed >= Self.timeoutSeconds {
                active.removeValue(forKey: pcId)
                timedOutIds.insert(pcId)
                continue
            }
            attempt.elapsedSeconds = elapsed
            attempt.tickCount += 1
            active[pcId] = attempt
            if attempt.tickCount % Self.resendIntervalTicks == 0 {
                effects.append(.sendMagicPacket(
                    pcId: pcId,
                    macAddress: attempt.macAddress,
                    lastKnownIp: attempt.lastKnownIp,
                    attemptToken: attempt.attemptToken
                ))
            }
            effects.append(.pollHost(pcId: pcId, attemptToken: attempt.attemptToken))
        }
        if active.isEmpty {
            effects.append(.stopTicker)
        }
        return effects
    }

    /// Marks `pcId` online. When `attemptToken` is supplied (from a poll),
    /// stale tokens from cancelled/superseded attempts are ignored. When
    /// `attemptToken` is nil (spontaneous discovery / reconnect / late answer),
    /// an active wake resolves with its queued app, whereas a `.timedOut` wake
    /// clears cleanly WITHOUT firing the expired queued app.
    @discardableResult
    package mutating func notifyOnline(pcId: String, attemptToken: UInt64? = nil) -> [WakeSessionEffect] {
        if let attempt = active[pcId] {
            if let attemptToken, attemptToken != attempt.attemptToken {
                return []
            }
            active.removeValue(forKey: pcId)
            timedOutIds.remove(pcId)
            var effects: [WakeSessionEffect] = [
                .hostAwoke(pcId: pcId, queuedAppId: attempt.queuedAppId, attemptToken: attempt.attemptToken)
            ]
            if active.isEmpty {
                effects.append(.stopTicker)
            }
            return effects
        }
        if attemptToken == nil {
            timedOutIds.remove(pcId)
        }
        return []
    }

    @discardableResult
    package mutating func forget(pcId: String) -> [WakeSessionEffect] {
        cancel(pcId: pcId)
    }

    package mutating func migrate(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        if let attempt = active.removeValue(forKey: oldId) {
            active[newId] = attempt
        }
        if timedOutIds.remove(oldId) != nil {
            timedOutIds.insert(newId)
        }
    }
}
