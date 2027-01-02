// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Observation
import XCTest
@testable import DishEngine

@MainActor
final class ConnectionsCoordinatorNoticePolicyTests: XCTestCase {

    /// The person's own attempt says why it failed; a silent one only when
    /// the failure needs them, never that the PC was merely off.
    func testOnlyAFailureOfTheConnectionIsTheRowsToWord() {
        XCTAssertFalse(isRowNotice(.controllerNotApplied, attempt: .own), "the apply's word on the pad's row")
        XCTAssertFalse(isRowNotice(.noServersFound, attempt: .own), "the page's empty state")
        XCTAssertFalse(isRowNotice(.localNetworkDenied, attempt: .own), "the page's denied state")
        XCTAssertTrue(isRowNotice(.unreachable(detail: ""), attempt: .own))
        XCTAssertFalse(isRowNotice(.unreachable(detail: ""), attempt: .silent), "a PC that is off is not news")
        XCTAssertFalse(isRowNotice(.noSharedKey, attempt: .silent))
        XCTAssertTrue(isRowNotice(.repairNeeded, attempt: .silent))
        XCTAssertTrue(isRowNotice(.satelliteUpdateRequired, attempt: .silent))
        XCTAssertTrue(isRowNotice(.dataPathBlocked, attempt: .silent))
        XCTAssertTrue(isRowNotice(.sessionReplaced, attempt: .silent))
        XCTAssertTrue(isRowNotice(.identityChanged, attempt: .silent))
        XCTAssertTrue(endsAReach(.unreachable(detail: "")))
        XCTAssertFalse(endsAReach(.controllerNotApplied), "the slot's business, not the link's")
    }

    /// A PUT that did not grant: an identity that changed, no HTTPS answer
    /// at all, or an answer that refused.
    func testAPutThatDidNotGrantIsReadForWhatItWas() {
        XCTAssertEqual(refusedOpenFailure(identityChanged: true, reachable: false, detail: nil), .identityChanged)
        XCTAssertEqual(refusedOpenFailure(identityChanged: false, reachable: false, detail: "timed out"), .unreachable(detail: "timed out"))
        XCTAssertEqual(refusedOpenFailure(identityChanged: false, reachable: true, detail: "busy"), .sessionRefused(detail: "busy"))
    }

    /// A failure is worded while the PC rests, falters or wants a PIN, and
    /// not while it is up or being reached for, when the state says more.
    func testANoticeShowsOnlyWhileThePCRestsOrWantsAPin() {
        let failure = ConnectionFailure.unreachable(detail: "")
        XCTAssertEqual(attemptNotice(failure, live: .saved), failure)
        XCTAssertEqual(attemptNotice(failure, live: .ready), failure)
        XCTAssertEqual(attemptNotice(failure, live: .stale), failure)
        XCTAssertNil(attemptNotice(failure, live: .connecting))
        XCTAssertNil(attemptNotice(failure, live: .connected))
        XCTAssertEqual(attemptNotice(failure, live: .unstable), failure, "a faltering session shows what explains it")
        XCTAssertNil(attemptNotice(nil, live: .saved))
    }

    func testDirectCoordinatorNoticesReachingFactsAndPureHelpers() throws {
        let defaults = try TestDefaults.fresh(self)
        let network = TestNetwork.stack(defaults: defaults)
        let onboarding = OnboardingPreferenceStore(defaults: defaults)
        let coordinator = ConnectionsCoordinator(network: network, onboarding: onboarding, screen: ScreenSessionManager.quiet())
        coordinator.wireNetwork()
        coordinator.followReaching()

        let pc = network.poolSatellite("direct")
        XCTAssertEqual(coordinator.poolLive(pc.id), .saved)
        XCTAssertEqual(coordinator.pairedFacts.map(\.id), [pc.id])
        XCTAssertEqual(coordinator.foundFacts, [])
        XCTAssertNil(coordinator.liveLatencyMs(for: pc.id))

        coordinator.recordNotice(.unreachable(detail: "off"), for: pc.id)
        XCTAssertNotNil(coordinator.attemptNotices.state[pc.id])
        coordinator.clearNotice(pc.id)
        XCTAssertNil(coordinator.attemptNotices.state[pc.id])
        coordinator.clearNoticesOfLiveRows()

        coordinator.startReaching(pc.id)
        XCTAssertTrue(coordinator.reaching.state.contains(pc.id))
        coordinator.stopReaching(pc.id)
        XCTAssertFalse(coordinator.reaching.state.contains(pc.id))

        XCTAssertTrue(needsThePerson(.repairNeeded))
        XCTAssertFalse(needsThePerson(.unreachable(detail: "")))
        XCTAssertEqual(wholeMilliseconds(4.6), 5)
        XCTAssertEqual(wholeMilliseconds(nil), 0)
    }
}
