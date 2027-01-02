// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import Synchronization
import XCTest
@testable import DishEngine

/// What a watch reads on each tick, in the test's hands.
@MainActor
private final class Reading<Value> {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// The control plane keeps time on tickers its owner hands in: each cadence
/// here is fired by hand, so none of these waits.
@MainActor
final class ControlPlaneTickerTests: XCTestCase {

    private let tickers = ManualTickers()
    private let clock = ManualNow()

    private func makeWatch() -> ScreenAppCloseAndWatchCoordinator {
        ScreenAppCloseAndWatchCoordinator(now: clock.read, makeTicker: tickers.make)
    }

    // MARK: - A single awaited tick

    func testAWaitEndsWithItsTickAndStopsTheTicker() async {
        let ticker = ManualTicker()
        let waiting = Task { await ticker.wait(seconds: 2) }
        await ticker.started()
        XCTAssertEqual(ticker.starts, [2])
        ticker.fire()
        let ticked = await waiting.value
        XCTAssertTrue(ticked)
        XCTAssertFalse(ticker.running, "one wait is one tick")
    }

    func testACancelledWaitEndsWithoutItsTick() async {
        let ticker = ManualTicker()
        let waiting = Task { await ticker.wait(seconds: 2) }
        await ticker.started()
        waiting.cancel()
        let ticked = await waiting.value
        XCTAssertFalse(ticked)
        XCTAssertFalse(ticker.running)
    }

    // MARK: - Close app watch

    func testTheCloseWatchExpiresAfterItsDurationOncePerPC() {
        let watch = makeWatch()
        var expired: [String] = []
        var noticeUntil: Date?
        watch.armCloseWatch(appId: "steam", appName: "Steam", on: "den") { appId, _, until in
            expired.append("den \(appId)")
            noticeUntil = until
        }
        watch.armCloseWatch(appId: "hades", appName: "Hades", on: "office") { appId, _, _ in expired.append("office \(appId)") }
        let armed = tickers.running(every: ScreenAppCloseAndWatchCoordinator.closeAppWatchSeconds)
        XCTAssertEqual(armed.count, 2, "each PC's watch keeps its own time")

        armed[0].fire()
        XCTAssertEqual(expired, ["den steam"])
        XCTAssertEqual(noticeUntil, clock.date.addingTimeInterval(ScreenAppCloseAndWatchCoordinator.transientNoticeSeconds))
        XCTAssertFalse(armed[0].running, "a watch expires once")
        XCTAssertTrue(armed[1].running)

        watch.cancelCloseWatch(for: "office")
        XCTAssertFalse(armed[1].running)
    }

    func testArmingAPCsCloseWatchAgainReplacesTheOneItHad() {
        let watch = makeWatch()
        var expired: [String] = []
        watch.closeAppWatchDuration = 3
        watch.armCloseWatch(appId: "first", appName: "", on: "den") { appId, _, _ in expired.append(appId) }
        let first = tickers.running(every: 3)
        watch.armCloseWatch(appId: "second", appName: "", on: "den") { appId, _, _ in expired.append(appId) }
        XCTAssertEqual(first.map(\.running), [false])
        tickers.running(every: 3).forEach { $0.fire() }
        XCTAssertEqual(expired, ["second"])
    }

    // MARK: - Still picture

    func testAStillPictureLetsTheScreenGoAfterTenMinutesAndAMovingOneHoldsIt() throws {
        let watch = makeWatch()
        let posted = Reading<Int64?>(1)
        watch.startStillPictureWatch(
            activePictureFrames: { posted.value },
            isStillActive: { true },
            telemetrySnapshotProvider: { ScreenTelemetrySnapshot() }
        )
        let check = try XCTUnwrap(tickers.running(every: ScreenAppCloseAndWatchCoordinator.stillPictureCheckSeconds).first)
        XCTAssertTrue(watch.pictureHoldingScreenAwake)

        check.fire()
        clock.date.addTimeInterval(ScreenAppCloseAndWatchCoordinator.stillPictureLapseSeconds - 1)
        check.fire()
        XCTAssertTrue(watch.pictureHoldingScreenAwake, "not yet ten minutes without a new frame")
        clock.date.addTimeInterval(1)
        check.fire()
        XCTAssertFalse(watch.pictureHoldingScreenAwake)

        posted.value = 2
        check.fire()
        XCTAssertTrue(watch.pictureHoldingScreenAwake, "a new frame holds the screen again")

        posted.value = nil
        check.fire()
        XCTAssertFalse(watch.pictureHoldingScreenAwake)
        XCTAssertFalse(check.running, "with no picture left there is nothing to watch")
    }

    // MARK: - Telemetry

    func testTelemetryIsPublishedTwiceASecondWhileAStreamIsActive() throws {
        let watch = makeWatch()
        let active = Reading(true)
        let snapshot = Reading(ScreenTelemetrySnapshot())
        snapshot.value.fps = 60
        watch.startTelemetryTimerIfNeeded(isActive: { active.value }, snapshotProvider: { snapshot.value })
        let publish = try XCTUnwrap(tickers.running(every: ScreenAppCloseAndWatchCoordinator.telemetryPublishIntervalSeconds).first)
        XCTAssertEqual(watch.telemetry.snapshot.fps, 60, "the first reading is published at once")

        snapshot.value.fps = 48
        XCTAssertEqual(watch.telemetry.snapshot.fps, 60)
        publish.fire()
        XCTAssertEqual(watch.telemetry.snapshot.fps, 48)

        watch.startTelemetryTimerIfNeeded(isActive: { active.value }, snapshotProvider: { snapshot.value })
        XCTAssertEqual(publish.starts.count, 1, "a running timer is not started again")

        active.value = false
        publish.fire()
        XCTAssertFalse(publish.running)
        XCTAssertFalse(watch.isTelemetryTimerRunning)
        XCTAssertEqual(watch.telemetry.snapshot, ScreenTelemetrySnapshot(), "an idle stream's telemetry is cleared")
    }

    // MARK: - Transient banner

    func testABannerIsClearedOnceJustAfterItsThreeSeconds() throws {
        let watch = makeWatch()
        var cleared: [Date] = []
        watch.scheduleTransientBannerClear { cleared.append($0) }
        let banner = try XCTUnwrap(tickers.running(every: ScreenAppCloseAndWatchCoordinator.bannerClearSeconds).first)
        XCTAssertGreaterThan(ScreenAppCloseAndWatchCoordinator.bannerClearSeconds, ScreenAppCloseAndWatchCoordinator.transientNoticeSeconds)

        clock.date.addTimeInterval(4)
        banner.fire()
        XCTAssertEqual(cleared, [clock.date])
        XCTAssertFalse(banner.running)

        watch.scheduleTransientBannerClear { cleared.append($0) }
        watch.cancelBannerNoticeTask()
        XCTAssertFalse(banner.running)
        XCTAssertEqual(cleared.count, 1)
    }

    // MARK: - Cast targets

    func testCastTargetsAreAskedForAtOnceAndAgainTwoSecondsAfterEachAnswer() async throws {
        let gateway = FakeScreenRestGateway()
        let cast = ScreenCastController(restGateway: gateway, makeTicker: tickers.make)
        let (updates, continuation) = AsyncStream.makeStream(of: ScreenTargetsResponse.self)
        cast.startTargetPolling(for: "den") { continuation.yield($0) }
        var answers = updates.makeAsyncIterator()

        _ = await answers.next()
        let poll = try XCTUnwrap(tickers.made.first)
        await poll.started()
        XCTAssertEqual(poll.starts, [ScreenCastController.targetPollSeconds])

        poll.fire()
        XCTAssertFalse(poll.running, "the next wait starts with the next answer")
        _ = await answers.next()
        await poll.started()
        XCTAssertEqual(poll.starts.count, 2)

        cast.cancelTargetPolling(for: "den")
        XCTAssertFalse(poll.running)
        XCTAssertEqual(tickers.made.count, 1, "one PC, one timer")
    }

    func testAnAnswerThatEndsThePollingArmsNoFurtherWait() async {
        let cast = ScreenCastController(restGateway: FakeScreenRestGateway(), makeTicker: tickers.make)
        let (updates, continuation) = AsyncStream.makeStream(of: ScreenTargetsResponse.self)
        cast.startTargetPolling(for: "den") { [weak cast] answer in
            cast?.cancelTargetPolling(for: "den")
            continuation.yield(answer)
        }
        var answers = updates.makeAsyncIterator()

        _ = await answers.next()

        XCTAssertEqual(tickers.made.map(\.starts), [[]], "a poll its own answer ended waits for nothing")
    }

    // MARK: - Reconnect backoff

    func testARetryFiresAfterItsBackoffAndEachAttemptWaitsLonger() throws {
        let defaults = try TestDefaults.fresh(self)
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil))
        let scheduler = SatelliteReconnectScheduler(store: store, now: clock.read, makeTicker: tickers.make)
        var fired: [String] = []

        scheduler.scheduleRetry("den") { fired.append($0) }
        let first = try XCTUnwrap(tickers.made.last)
        XCTAssertEqual(first.starts, [TimeInterval(backoffDelayMs(attempt: 1)) / 1000])
        XCTAssertEqual(scheduler.armedRetryIdsForTesting, ["den"])
        first.fire()
        XCTAssertEqual(fired, ["den"])
        XCTAssertFalse(first.running, "a retry fires once")
        XCTAssertEqual(scheduler.armedRetryIdsForTesting, [])

        scheduler.scheduleRetry("den") { fired.append($0) }
        let second = try XCTUnwrap(tickers.made.last)
        XCTAssertEqual(second.starts, [TimeInterval(backoffDelayMs(attempt: 2)) / 1000])

        scheduler.suppressRetry("den")
        XCTAssertFalse(second.running)
        scheduler.scheduleRetry("den") { fired.append($0) }
        XCTAssertEqual(tickers.made.count, 2, "a suppressed PC arms nothing")

        scheduler.clearRetry("den")
        scheduler.scheduleRetry("den") { fired.append($0) }
        scheduler.clearRetry("den")
        XCTAssertEqual(tickers.made.last?.running, false)
        XCTAssertEqual(fired, ["den"])
    }

    // MARK: - Approval poll

    func testTheApprovalPollWaitsOneIntervalOnItsTicker() async throws {
        let defaults = try TestDefaults.fresh(self)
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil))
        let polling = WifiConnectionManager.ApprovalPolling(intervalMs: 1500, timeoutMs: 120_000)
        let pairing = SatellitePairingCoordinator(
            auth: SatelliteAuthContext(store: store, deviceName: testDeviceName),
            approvalPolling: polling,
            makeTicker: tickers.make
        )
        let ticker = ManualTicker()
        let waiting = Task { await pairing.waitOneInterval(on: ticker) }
        await ticker.started()
        XCTAssertEqual(ticker.starts, [1.5])
        ticker.fire()
        let goesOn = await waiting.value
        XCTAssertTrue(goesOn)

        let cancelled = Task { await pairing.waitOneInterval(on: ticker) }
        await ticker.started()
        cancelled.cancel()
        let stops = await cancelled.value
        XCTAssertFalse(stops, "a cancelled poll asks no more")
    }

    func testApprovalPollTimesOutByMonotonicClockRatherThanCountingIntervals() async throws {
        struct UnreachableTransport: HTTPTransport {
            func data(for _: URLRequest) async throws -> (Data, URLResponse) {
                throw URLError(.timedOut)
            }

            func boundedData(for _: URLRequest, maxBytes _: Int) async throws -> (Data, URLResponse, Bool) {
                throw URLError(.timedOut)
            }
        }
        let defaults = try TestDefaults.fresh(self)
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil))
        let auth = SatelliteAuthContext(store: store, deviceName: testDeviceName)
        auth.pairing = PairingClient(transport: UnreachableTransport())
        let clock = Mutex<TimeInterval>(100)
        let polling = WifiConnectionManager.ApprovalPolling(
            intervalMs: 2000,
            timeoutMs: 120_000,
            uptimeSeconds: { clock.withLock { $0 } }
        )
        let pairing = SatellitePairingCoordinator(
            auth: auth,
            approvalPolling: polling,
            makeTicker: tickers.make
        )
        let server = DiscoveredServer(name: "Desk", ip: "127.0.0.1", udpPort: 9876, pairPort: 9443, httpPort: 9443, machineId: "desk")
        let conn = WifiConnection(id: server.id, server: server)
        pairing.pairingAttempts.awaitApproval(conn.id, clientPin: "1234")
        let pollingTask = Task { await pairing.pollApprovalForTesting(conn: conn, server: server) }
        let created = await waitUntil { !self.tickers.made.isEmpty }
        XCTAssertTrue(created)
        let ticker = try XCTUnwrap(tickers.made.last)
        await ticker.started()
        // Advance monotonic clock past the 120 s budget in a single round (simulating slow network calls).
        clock.withLock { $0 += 125 }
        ticker.fire()
        await pollingTask.value
        XCTAssertEqual(pairing.pairingAttempts.state[conn.id]?.phase, .timedOut)
        XCTAssertGreaterThanOrEqual(pairing.pairingAttempts.state[conn.id]?.elapsedMs ?? 0, 120_000)
    }
}
