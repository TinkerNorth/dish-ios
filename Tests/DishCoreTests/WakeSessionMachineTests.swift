// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

/// Deterministic state-machine tests for `WakeSessionMachine` (`D-116`, `X-14`):
/// 90 s timeout, 15 s "Still waiting for the PC", 5 s magic-packet resend,
/// cancel-then-immediate-rewake monotonic token isolation, and late-answer policy.
final class WakeSessionMachineTests: XCTestCase {

    func testNinetySecondWindowFifteenSecondStillWaitingAndFiveSecondResend() {
        var machine = WakeSessionMachine()
        let start = machine.start(pcId: "pc-1", macAddress: "AA:BB:CC:DD:EE:FF", lastKnownIp: "10.0.0.5", queuedAppId: "hades", now: 1000)
        XCTAssertEqual(machine.phase(for: "pc-1"), .waking(stillWaiting: false))
        let token = machine.currentToken(for: "pc-1")
        XCTAssertEqual(token, 1)
        XCTAssertEqual(start, [
            .sendMagicPacket(pcId: "pc-1", macAddress: "AA:BB:CC:DD:EE:FF", lastKnownIp: "10.0.0.5", attemptToken: 1),
            .pollHost(pcId: "pc-1", attemptToken: 1),
            .startTicker
        ])

        for sec in 1 ..< 15 {
            let effects = machine.tick(now: 1000 + Double(sec))
            XCTAssertEqual(machine.phase(for: "pc-1"), .waking(stillWaiting: false))
            let sentMagic = effects.contains {
                if case .sendMagicPacket = $0 {
                    return true
                }
                return false
            }
            XCTAssertEqual(sentMagic, sec % 5 == 0, "magic packet resends every 5 s (sec=\(sec))")
        }

        let at15 = machine.tick(now: 1015)
        XCTAssertEqual(machine.phase(for: "pc-1"), .waking(stillWaiting: true), "15 s transitions to Still waiting for the PC")
        XCTAssertTrue(at15.contains(.pollHost(pcId: "pc-1", attemptToken: 1)))

        let at89 = machine.tick(now: 1089)
        XCTAssertEqual(machine.phase(for: "pc-1"), .waking(stillWaiting: true))
        XCTAssertFalse(at89.contains(.stopTicker))

        let at90 = machine.tick(now: 1090)
        XCTAssertEqual(machine.phase(for: "pc-1"), .timedOut, "90 s transitions to timedOut")
        XCTAssertEqual(at90, [.stopTicker])
        XCTAssertFalse(machine.hasActiveWakes)
    }

    func testCancelThenImmediateRewakeIsolatesStaleAttemptTokens() {
        var machine = WakeSessionMachine()
        _ = machine.start(pcId: "pc-1", macAddress: "AA:BB:CC:DD:EE:FF", lastKnownIp: nil, queuedAppId: "old-game", now: 0)
        XCTAssertEqual(machine.currentToken(for: "pc-1"), 1)

        XCTAssertEqual(machine.cancel(pcId: "pc-1"), [.stopTicker])
        XCTAssertEqual(machine.phase(for: "pc-1"), .idle)
        XCTAssertEqual(machine.notifyOnline(pcId: "pc-1", attemptToken: 1), [])

        _ = machine.start(pcId: "pc-1", macAddress: "AA:BB:CC:DD:EE:FF", lastKnownIp: nil, queuedAppId: "new-game", now: 1)
        XCTAssertEqual(machine.currentToken(for: "pc-1"), 2)

        XCTAssertEqual(
            machine.notifyOnline(pcId: "pc-1", attemptToken: 1),
            [],
            "stale poll from cancelled attempt 1 must never resolve attempt 2"
        )
        XCTAssertEqual(machine.phase(for: "pc-1"), .waking(stillWaiting: false))

        let resolved = machine.notifyOnline(pcId: "pc-1", attemptToken: 2)
        XCTAssertEqual(resolved, [
            .hostAwoke(pcId: "pc-1", queuedAppId: "new-game", attemptToken: 2),
            .stopTicker
        ])
        XCTAssertEqual(machine.phase(for: "pc-1"), .idle)
    }

    func testLateAnswerAfterTimeoutClearsFailedStateWithoutAutoLaunchingExpiredGame() {
        var machine = WakeSessionMachine()
        _ = machine.start(pcId: "pc-1", macAddress: "AA:BB:CC:DD:EE:FF", lastKnownIp: "10.0.0.5", queuedAppId: "hades", now: 100)
        _ = machine.tick(now: 190)
        XCTAssertEqual(machine.phase(for: "pc-1"), .timedOut)

        let lateEffects = machine.notifyOnline(pcId: "pc-1", attemptToken: nil)
        XCTAssertEqual(lateEffects, [], "late answer after 90 s timeout must NOT launch expired queued app")
        XCTAssertEqual(machine.phase(for: "pc-1"), .idle, "late answer clears timedOut immediately")
    }

    func testForgetAndMigrateCleanUpAndTransferActiveAndTimedOutState() {
        var machine = WakeSessionMachine()
        _ = machine.start(pcId: "old-id", macAddress: "AA:BB:CC:DD:EE:FF", lastKnownIp: "10.0.0.5", queuedAppId: "steam", now: 0)
        machine.migrate(from: "old-id", to: "new-id")
        XCTAssertEqual(machine.phase(for: "old-id"), .idle)
        XCTAssertEqual(machine.phase(for: "new-id"), .waking(stillWaiting: false))

        XCTAssertEqual(machine.forget(pcId: "new-id"), [.stopTicker])
        XCTAssertEqual(machine.phase(for: "new-id"), .idle)
    }
}
