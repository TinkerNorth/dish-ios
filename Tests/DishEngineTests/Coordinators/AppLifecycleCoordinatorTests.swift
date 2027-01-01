// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// A model whose clock the test drives.
@MainActor
private struct ClockedModel {
    let container: AppContainer
    let ticker = ManualTicker()
    let now = ManualNow()
    let localNetwork = RecordedLocalNetworkAccess()

    init(_ test: XCTestCase) throws {
        let defaults = try TestDefaults.fresh(test)
        container = AppContainer(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            streamSettings: StreamSettingsStores(defaults: defaults),
            padArrange: PadArrangeStore(defaults: defaults),
            clock: ClockSource(ticker: ticker, now: now.read),
            localNetwork: localNetwork,
            pads: ControllerStack(source: FakeControllerSource(), defaults: defaults),
            network: TestNetwork.stack(defaults: defaults),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults)
        )
    }
}

@MainActor
final class AppLifecycleCoordinatorTests: XCTestCase {

    func testConnectionsAppearingStartsTheClockAndATickMovesNow() throws {
        let clocked = try ClockedModel(self)
        clocked.container.connectionsStore.pageAppeared(.connections)
        XCTAssertEqual(clocked.container.shellFacts.now, clocked.now.date)
        clocked.now.date = clocked.now.date.addingTimeInterval(60)
        clocked.ticker.fire()
        XCTAssertEqual(clocked.container.shellFacts.now, clocked.now.date)
    }

    func testConnectionsDisappearingStopsTheClock() throws {
        let clocked = try ClockedModel(self)
        clocked.container.connectionsStore.pageAppeared(.connections)
        clocked.container.connectionsStore.pageDisappeared(.connections)
        XCTAssertFalse(clocked.ticker.running)
    }

    func testTheDimRunsTheClockWhileItIsUp() throws {
        let clocked = try ClockedModel(self)
        clocked.container.connectionsStore.pageAppeared(.dim)
        XCTAssertTrue(clocked.ticker.running)
        clocked.container.connectionsStore.pageDisappeared(.dim)
        XCTAssertFalse(clocked.ticker.running)
    }

    func testTheClockIsIdleUntilAPageAsksForIt() throws {
        let clocked = try ClockedModel(self)
        XCTAssertEqual(clocked.ticker.starts, [])
    }

    /// The Connections tab looks for PCs as it opens, through the seam, once
    /// the primer has explained the question that scan makes iOS ask.
    func testConnectionsAppearingLooksForPCsOnceThePrimerWasSeen() throws {
        let clocked = try ClockedModel(self)
        clocked.container.onboarding.markLocalNetworkPrimed()
        clocked.container.connectionsStore.pageAppeared(.connections)
        XCTAssertEqual(clocked.localNetwork.scans, 1)
        clocked.container.connectionsStore.pageDisappeared(.connections)
        XCTAssertEqual(clocked.localNetwork.scans, 1, "one scan per appearance")
    }

    /// Before the primer iOS has not been asked, and the tab opening is not
    /// the place to ask it: the tab opens with no scan, and its clock still runs.
    func testConnectionsAppearingBeforeThePrimerRunsNoScan() throws {
        let clocked = try ClockedModel(self)
        clocked.container.connectionsStore.pageAppeared(.connections)
        XCTAssertEqual(clocked.localNetwork.scans, 0)
        XCTAssertTrue(clocked.ticker.running, "the page still words its times")
    }

    /// The person's own scan needs no more explaining: after it, the tab's
    /// opening scan runs.
    func testAPersonsOwnScanCountsAsTheQuestionExplained() throws {
        let clocked = try ClockedModel(self)
        clocked.container.connectionsStore.startScan()
        XCTAssertTrue(clocked.container.onboarding.state.localNetworkPrimed)
        clocked.container.connectionsStore.pageAppeared(.connections)
        XCTAssertEqual(clocked.localNetwork.scans, 2)
    }

    /// The address sheet words only what happens to its own attempt: the
    /// last attempt's failure on the typed PC goes as the sheet appears.
    func testTheAddressSheetAppearingClearsTheLastAttemptsNotice() throws {
        let clocked = try ClockedModel(self)
        XCTAssertTrue(clocked.container.connectionsStore.addByAddress("192.0.2.1"))
        let id = try XCTUnwrap(clocked.container.connectionsStore.connectionsFacts.addedByAddress?.id)
        clocked.container.recordNotice(.unreachable(detail: "timed out"), for: id)
        clocked.container.connectionsStore.disconnect(id)
        XCTAssertNotNil(
            clocked.container.connectionsStore.connectionsFacts.addedByAddress?.failure,
            "a resting PC carries its last failure"
        )
        clocked.container.connectionsStore.pageAppeared(.addByAddress)
        XCTAssertNil(clocked.container.connectionsStore.connectionsFacts.addedByAddress?.failure)
        XCTAssertEqual(clocked.localNetwork.scans, 0, "the sheet runs no scan")
    }

    /// Pull to refresh is the person's own scan, through the seam; with no
    /// discovery running behind it there is nothing to wait for.
    func testPullToRefreshLooksForPCsThroughTheSeam() async throws {
        let clocked = try ClockedModel(self)
        await clocked.container.connectionsStore.refreshConnections()
        XCTAssertEqual(clocked.localNetwork.scans, 1)
    }

    func testDirectLifecycleFactsPreferencesSessionsAndSceneTransitions() throws {
        let clocked = try ClockedModel(self)
        let lifecycle = clocked.container.coordinators.lifecycle
        let pc = clocked.container.poolSatellite("life").id

        XCTAssertEqual(lifecycle.clockNow, clocked.now.date)
        XCTAssertEqual(lifecycle.reachabilityStatus, .wifi)
        XCTAssertEqual(lifecycle.reachabilityLinkKind, .wifi)
        XCTAssertFalse(lifecycle.dimAllowed.state)
        XCTAssertFalse(lifecycle.lowPowerDue)
        XCTAssertFalse(lifecycle.hasLiveBoundController)
        XCTAssertFalse(lifecycle.hasLiveSession)
        XCTAssertEqual(lifecycle.connectionsBadgeCount, 0)
        XCTAssertFalse(lifecycle.hasTroubledSession)
        XCTAssertEqual(lifecycle.sessionFacts.sessions, lifecycle.liveSessionsWithoutLatency)

        lifecycle.setCrashReportingEnabled(false)
        XCTAssertFalse(lifecycle.preferencesFacts.crashReportingEnabled)
        lifecycle.setTelemetryHudMode(.compact)
        XCTAssertEqual(lifecycle.telemetryHudMode, .compact)
        lifecycle.cyclePictureTelemetryHudMode()
        XCTAssertEqual(lifecycle.telemetryHudMode, .full)

        lifecycle.observeLowPower()
        lifecycle.syncDiagnosticsRunning()
        lifecycle.reconnectSession(pc)
        lifecycle.reconnectAllFailed()
        XCTAssertEqual(lifecycle.disconnectAllSessions(), 1)

        lifecycle.enteredForeground()
        lifecycle.enteredInactive()
        lifecycle.enteredBackground()
    }
}
