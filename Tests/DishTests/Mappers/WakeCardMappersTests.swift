// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation
import XCTest
@testable import Dish

/// D-116 Wake-on-LAN UI mapper tests across iOS/iPadOS PC cards, Play cards,
/// and PC Detail power sections (`X-14`).
final class WakeCardMappersTests: XCTestCase {
    private let words = L10n.app
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func offlinePc(phase: PcWakePhase, hasMac: Bool = true) -> ConnectionFact {
        ConnectionFact(
            id: "pc-1",
            name: "Den PC",
            address: "192.168.1.50",
            kind: .satellite,
            state: .offline(lastSeen: nil),
            wakePhase: phase,
            hasLearnedMac: hasMac
        )
    }

    private func playScreen() -> PcScreenFact {
        PcScreenFact(
            id: "pc-1",
            pcName: "Den PC",
            linkState: .saved,
            showsPlayCard: true,
            rememberedApps: [RememberedScreenApp(id: "steam", kind: "app", name: "Steam")]
        )
    }

    func testPcCardMapsWakingStillWaitingAndTimedOutWithTonalCancelAndTryAgain() {
        let waking = pcCardState(offlinePc(phase: .waking(stillWaiting: false)), now: now, paired: true, words: words)
        XCTAssertEqual(waking.mark, .busy)
        XCTAssertEqual(waking.statusText, words.wakingStatus)
        XCTAssertEqual(waking.actionsBar.map(\.title), [words.cancel])
        XCTAssertEqual(waking.actionsBar.first?.emphasis, .tonal)
        XCTAssertEqual(waking.actionsBar.first?.disabled, false)
        XCTAssertEqual(waking.actionsBar.first?.action, .cancelWake(id: "pc-1"))

        let still = pcCardState(offlinePc(phase: .waking(stillWaiting: true)), now: now, paired: true, words: words)
        XCTAssertTrue(still.statusText.contains(words.stillWaitingForPc))
        XCTAssertEqual(still.actionsBar.first?.action, .cancelWake(id: "pc-1"))

        let timedOut = pcCardState(offlinePc(phase: .timedOut), now: now, paired: true, words: words)
        XCTAssertEqual(timedOut.statusText, words.pcDidNotWake("Den PC"))
        XCTAssertEqual(timedOut.actionsBar.map(\.title), [words.tryAgain])
        XCTAssertEqual(timedOut.actionsBar.first?.action, .wake(id: "pc-1"))
    }

    func testPlayCardDisablesTilesWhileWakingShowsStillWaitingAt15sAndCancelTonal() {
        let waking = playCardState(playScreen(), connection: offlinePc(phase: .waking(stillWaiting: false)), words: words)
        XCTAssertEqual(waking.status.mark, .busy)
        XCTAssertEqual(waking.status.text, words.wakingStatus)
        XCTAssertTrue(waking.tiles.allSatisfy { !$0.enabled })
        XCTAssertEqual(waking.secondaryButton?.title, words.cancel)
        XCTAssertEqual(waking.secondaryButton?.emphasis, .tonal)
        XCTAssertEqual(waking.secondaryButton?.disabled, false)
        XCTAssertEqual(waking.secondaryButton?.action, .cancelWake(pcId: "pc-1"))

        let still = playCardState(playScreen(), connection: offlinePc(phase: .waking(stillWaiting: true)), words: words)
        XCTAssertEqual(still.status.text, words.stillWaitingForPc)
        XCTAssertEqual(still.secondaryButton?.action, .cancelWake(pcId: "pc-1"))

        let timedOut = playCardState(playScreen(), connection: offlinePc(phase: .timedOut), words: words)
        XCTAssertEqual(timedOut.status.text, words.pcDidNotWake("Den PC"))
        XCTAssertEqual(timedOut.secondaryButton?.title, words.tryAgain)
        XCTAssertEqual(timedOut.secondaryButton?.action, .wakePc(pcId: "pc-1"))
    }

    func testPcDetailPowerMapsCancelAndRetryCleanly() {
        let waking = pcPowerState(pc: offlinePc(phase: .waking(stillWaiting: true)), hasLearnedMac: true, waking: true, words: words)
        XCTAssertEqual(waking?.wakeStatusText, words.stillWaitingForPc)
        XCTAssertEqual(waking?.wakeCancelTitle, words.cancel)
        XCTAssertNil(waking?.wakeTitle)

        let timedOut = pcPowerState(pc: offlinePc(phase: .timedOut), hasLearnedMac: true, waking: false, words: words)
        XCTAssertEqual(timedOut?.wakeStatusText, words.pcDidNotWake("Den PC"))
        XCTAssertEqual(timedOut?.wakeTitle, words.tryAgain)
        XCTAssertNil(timedOut?.wakeCancelTitle)
    }

    func testConnectingDuringSilentWakePollKeepsWakingStatusPowerSectionAndCancelWakeAction() throws {
        let connectingWake = ConnectionFact(
            id: "pc-1",
            name: "Den PC",
            address: "192.168.1.50",
            kind: .satellite,
            state: .connecting,
            wakePhase: .waking(stillWaiting: true),
            hasLearnedMac: true
        )
        let card = pcCardState(connectingWake, now: now, paired: true, words: words)
        XCTAssertEqual(card.mark, .busy)
        XCTAssertTrue(card.statusText.contains(words.stillWaitingForPc), "silent WoL connect poll must not flicker to Connecting")
        XCTAssertEqual(card.actionsBar.map(\.action), [.cancelWake(id: "pc-1")], "PC Card Cancel must cancel WoL, not only disconnect")

        let power = try XCTUnwrap(pcPowerState(pc: connectingWake, hasLearnedMac: true, waking: true, words: words))
        XCTAssertEqual(power.wakeStatusText, words.stillWaitingForPc)
        XCTAssertEqual(power.wakeCancelTitle, words.cancel)
        XCTAssertFalse(pcActions(connectingWake, words: words).contains { $0.action == .cancel })

        let detailPage = pcDetailPageState(facts: FactsFixture.shell(paired: [connectingWake]), id: connectingWake.id, words: words)
        guard case let .pc(detail) = detailPage.content else { return XCTFail("expected PC detail") }
        XCTAssertTrue(detail.status.line.contains(words.stillWaitingForPc))
        XCTAssertEqual(detail.power?.wakeCancelTitle, words.cancel)
    }
}
