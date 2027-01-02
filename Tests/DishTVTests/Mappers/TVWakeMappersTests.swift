// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import XCTest
@testable import DishTV

/// D-116 Wake-on-LAN tvOS mapper tests covering Home Play Lanes and PC Detail (`X-14`).
final class TVWakeMappersTests: XCTestCase {
    private let words = L10n.app

    private func offlinePc(phase: PcWakePhase) -> ConnectionFact {
        ConnectionFact(
            id: "pc-1",
            name: "Living Room PC",
            address: "192.168.1.50",
            kind: .satellite,
            state: .offline(lastSeen: nil),
            wakePhase: phase,
            hasLearnedMac: true
        )
    }

    func testHomeLaneDisablesTilesWhileWakingShowsStillWaitingAndOffersCancelThenTryAgain() {
        let wakingLane = tvPlayLanes(
            paired: [offlinePc(phase: .waking(stillWaiting: false))],
            screenPcs: [],
            wakingPcIds: ["pc-1"],
            macResolver: { _ in true },
            words: words
        ).first
        XCTAssertEqual(wakingLane?.statusText, words.wakingStatus)
        XCTAssertEqual(wakingLane?.headerAction, .cancelWake(pcId: "pc-1"))
        XCTAssertEqual(wakingLane?.tiles.allSatisfy { !$0.isEnabled }, true)

        let stillLane = tvPlayLanes(
            paired: [offlinePc(phase: .waking(stillWaiting: true))],
            screenPcs: [],
            wakingPcIds: ["pc-1"],
            macResolver: { _ in true },
            words: words
        ).first
        XCTAssertEqual(stillLane?.statusText, words.stillWaitingForPc)
        XCTAssertEqual(stillLane?.headerAction, .cancelWake(pcId: "pc-1"))

        let timedOutLane = tvPlayLanes(
            paired: [offlinePc(phase: .timedOut)],
            screenPcs: [],
            wakingPcIds: [],
            macResolver: { _ in true },
            words: words
        ).first
        XCTAssertEqual(timedOutLane?.statusText, words.pcDidNotWake("Living Room PC"))
        XCTAssertEqual(timedOutLane?.headerAction, .retryWake(pcId: "pc-1"))
        XCTAssertEqual(timedOutLane?.tiles.allSatisfy { !$0.isEnabled }, true)
    }

    func testConnectionDetailMapsWakingStillWaitingCancelAndTryAgain() {
        let waking = tvConnectionDetailPageState(
            pcId: "pc-1",
            paired: [offlinePc(phase: .waking(stillWaiting: true))],
            found: [],
            homeCards: HomePlayCardsFacts(),
            power: PcPowerFacts(hasLearnedMac: true, wakePhase: .waking(stillWaiting: true)),
            words: words
        )
        XCTAssertEqual(waking.statusText, words.stillWaitingForPc)
        XCTAssertEqual(waking.wakeCancelTitle, words.cancel)
        XCTAssertNil(waking.wakeActionTitle)

        let timedOut = tvConnectionDetailPageState(
            pcId: "pc-1",
            paired: [offlinePc(phase: .timedOut)],
            found: [],
            homeCards: HomePlayCardsFacts(),
            power: PcPowerFacts(hasLearnedMac: true, wakePhase: .timedOut),
            words: words
        )
        XCTAssertEqual(timedOut.statusText, words.pcDidNotWake("Living Room PC"))
        XCTAssertEqual(timedOut.wakeActionTitle, words.tryAgain)
        XCTAssertNil(timedOut.wakeCancelTitle)
    }

    func testEffectiveWakePhaseAndResolvedLaneStatusHelpers() {
        let idle = offlinePc(phase: .idle)
        XCTAssertEqual(tvEffectiveWakePhase(pc: idle, wakingPcIds: ["pc-1"]), .waking(stillWaiting: false))
        XCTAssertEqual(tvEffectiveWakePhase(pc: offlinePc(phase: .timedOut), wakingPcIds: []), .timedOut)

        let base = (text: words.offline, color: DishTheme.muted, online: false)
        XCTAssertEqual(
            tvResolvedLaneStatus(wakePhase: .waking(stillWaiting: true), pcName: "PC", screen: nil, base: base, words: words).text,
            words.stillWaitingForPc
        )
        XCTAssertEqual(
            tvResolvedLaneStatus(wakePhase: .timedOut, pcName: "PC", screen: nil, base: base, words: words).text,
            words.pcDidNotWake("PC")
        )
    }

    func testTvHomeLaneKeepsCancelWakeAndStatusDuringSilentConnectingPoll() {
        let connectingWake = ConnectionFact(
            id: "pc-1",
            name: "Living Room PC",
            address: "192.168.1.50",
            kind: .satellite,
            state: .connecting,
            wakePhase: .waking(stillWaiting: true),
            hasLearnedMac: true
        )
        let lane = tvPlayLanes(
            paired: [connectingWake],
            screenPcs: [],
            wakingPcIds: ["pc-1"],
            macResolver: { _ in true },
            words: words
        ).first
        XCTAssertEqual(lane?.statusText, words.stillWaitingForPc)
        XCTAssertEqual(lane?.headerAction, .cancelWake(pcId: "pc-1"))
    }
}
