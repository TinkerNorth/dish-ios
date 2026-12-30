// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// The play screen's link-lost guard waits five seconds from the drop, once:
/// a later look at the link while the grace runs leaves it running, the link
/// coming back cancels it, and the next drop starts a new one.
@MainActor
final class PlaySurfaceCoordinatorLinkGuardTests: XCTestCase {

    private struct Stage {
        let container: AppContainer
        let graceTicker: ManualTicker
        let played: WifiConnection
        let other: WifiConnection
    }

    /// Two PCs in the pool, both live, with the on-screen controller bound to
    /// the first and its gamepad screen up.
    private func makeStage() throws -> Stage {
        let graceTicker = ManualTicker()
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self), playGraceTicker: graceTicker)
        let played = container.poolSatellite("grace-played")
        let other = container.poolSatellite("grace-other")
        XCTAssertTrue(container.network.hub.bind(
            slotId: onScreenSlotId,
            connectionId: played.id,
            capabilities: .none,
            emulateAs: .xboxWireless
        ))
        played.setSessionState(.live)
        other.setSessionState(.live)
        container.openGamepad()
        return Stage(container: container, graceTicker: graceTicker, played: played, other: other)
    }

    /// The session's state moves and the pool reports it, as a drop or a
    /// reconnect of that PC does.
    private func move(_ connection: WifiConnection, to state: SessionState) {
        connection.setSessionState(state)
        connection.onClientChanged?()
    }

    func testALiveLinkArmsNoGrace() throws {
        let stage = try makeStage()
        defer { stage.container.shutdown() }

        XCTAssertEqual(stage.graceTicker.starts, [])
        XCTAssertEqual(stage.container.playStore.playFacts?.linkLost, false)
    }

    func testASecondEvaluationDoesNotRestartTheRunningGrace() throws {
        let stage = try makeStage()
        defer { stage.container.shutdown() }

        move(stage.played, to: .faltering)
        XCTAssertEqual(stage.graceTicker.starts, [playDisconnectGraceSeconds])

        move(stage.other, to: .faltering)
        XCTAssertEqual(stage.graceTicker.starts.count, 1, "another PC's session event must not restart the grace")
        stage.container.openTouchpad()
        XCTAssertEqual(stage.graceTicker.starts.count, 1, "a play screen switch must not restart the grace")
        XCTAssertTrue(stage.graceTicker.running)
        XCTAssertEqual(stage.container.playStore.playFacts?.linkLost, false)

        stage.graceTicker.fire()
        XCTAssertFalse(stage.graceTicker.running)
        XCTAssertEqual(stage.container.playStore.playFacts?.linkLost, true)
    }

    func testAReconnectCancelsTheGraceAndALaterDropArmsItAgain() throws {
        let stage = try makeStage()
        defer { stage.container.shutdown() }

        move(stage.played, to: .faltering)
        XCTAssertTrue(stage.graceTicker.running)

        move(stage.played, to: .live)
        XCTAssertFalse(stage.graceTicker.running, "the link coming back cancels the grace")
        XCTAssertEqual(stage.container.playStore.playFacts?.linkLost, false)

        move(stage.played, to: .faltering)
        XCTAssertEqual(stage.graceTicker.starts, [playDisconnectGraceSeconds, playDisconnectGraceSeconds])
        XCTAssertTrue(stage.graceTicker.running)

        stage.graceTicker.fire()
        XCTAssertEqual(stage.container.playStore.playFacts?.linkLost, true)

        move(stage.played, to: .live)
        XCTAssertEqual(stage.container.playStore.playFacts?.linkLost, false, "the guard clears when the link returns")
    }
}
