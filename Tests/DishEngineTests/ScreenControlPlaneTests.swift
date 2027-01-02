// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Protocol 6 control-plane & D-91 auto-reconnect parity tests against the
/// in-process FakeSatellite:
/// - Explicit user Disconnect suppresses silent auto-reconnect & foreground sweeps
///   until the person asks again or Dish restarts; background close does not.
/// - `hostFeatures.screen` is requested only when `host.screen.supported == true`,
///   and reconcile adopts `allowScreen` flips in both directions without re-PUTting.
/// - Protocol 6 `HEARTBEAT` carries the 4-byte `screenEpoch` when screen is granted,
///   and `0x0018 SCREEN_STATE` delivers the new epoch lock-free to the manager.
/// - `/api/screen` GET, sparse POST, DELETE app, `/api/screen/targets` + polling,
///   and `ScreenGrantStore` persistence/revocation/migration.
@MainActor
final class ScreenControlPlaneTests: XCTestCase {

    private var fixture: SatelliteModelFixture!

    override func setUp() async throws {
        fixture = try SatelliteModelFixture(self)
    }

    override func tearDown() async throws {
        fixture?.tearDown()
        fixture = nil
    }

    // MARK: - D-91 auto-reconnect parity fix

    func testUserDisconnectSuppressesAutoReconnectAndForegroundSweepUntilUserConnects() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        XCTAssertEqual(fixture.satellite.sessionPuts.count, 1)

        fixture.container.connectionsStore.disconnect(fixture.serverId)
        XCTAssertEqual(fixture.network.wifi.get(fixture.serverId)?.state, .idle)

        // Silent sweeps (autoReconnectAll and foreground return) leave a
        // user-disconnected PC alone until asked again or Dish restarts.
        fixture.network.wifi.autoReconnectAll()
        fixture.container.enteredForeground()
        XCTAssertEqual(fixture.network.wifi.get(fixture.serverId)?.state, .idle)
        XCTAssertEqual(fixture.satellite.sessionPuts.count, 1)

        // Asking for the PC again lifts suppression and opens a new session.
        fixture.container.connectionsStore.connect(fixture.serverId)
        let reconnected = await fixture.waitUntil { self.fixture.network.wifi.get(self.fixture.serverId)?.state == .live }
        XCTAssertTrue(reconnected)
        XCTAssertEqual(fixture.satellite.sessionPuts.count, 2)
    }

    func testBackgroundCloseDoesNotSuppressForegroundAutoReconnect() async {
        fixture.container.onboarding.markLocalNetworkPrimed()
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        fixture.container.enteredBackground()
        XCTAssertEqual(fixture.network.wifi.get(fixture.serverId)?.state, .idle)

        fixture.container.enteredForeground()
        let back = await fixture.waitUntil { self.fixture.network.wifi.get(self.fixture.serverId)?.state == .live }
        XCTAssertTrue(back)
    }

    func testBackgroundCloseCanPreserveExcludedSoundSession() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        fixture.network.wifi.closeSessionsForBackground(excluding: [fixture.serverId])
        XCTAssertEqual(fixture.network.wifi.get(fixture.serverId)?.state, .live)
    }

    // MARK: - Protocol 6 session negotiation & capabilities

    func testSessionRequestsScreenOnlyWhenSupportedAndRecordsGrant() async throws {
        fixture.satellite.screenSupported = true
        fixture.satellite.soundSupported = true
        fixture.satellite.allowScreen = true

        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        let conn = try XCTUnwrap(fixture.network.wifi.get(fixture.serverId))
        XCTAssertEqual(conn.settledProtocolVersion, 8)
        XCTAssertTrue(fixture.satellite.lastScreenRequested)
        XCTAssertTrue(conn.hostScreenPresent)
        XCTAssertTrue(conn.hostScreenSupported)
        XCTAssertTrue(conn.hostSoundSupported)
        XCTAssertTrue(conn.screenGranted)
        XCTAssertNil(conn.screenDenyReason)
        XCTAssertTrue(fixture.network.wifi.screenGrants.showsPlayCard(for: fixture.serverId))
    }

    func testSessionOmitsScreenRequestWhenHostDoesNotSupportScreen() async throws {
        fixture.satellite.screenSupported = false
        fixture.satellite.allowScreen = true

        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        let conn = try XCTUnwrap(fixture.network.wifi.get(fixture.serverId))
        XCTAssertFalse(fixture.satellite.lastScreenRequested)
        XCTAssertFalse(conn.hostScreenSupported)
        XCTAssertFalse(conn.screenGranted)
        XCTAssertFalse(fixture.network.wifi.screenGrants.showsPlayCard(for: fixture.serverId))
    }

    func testDeniedScreenGrantCarriesReasonAndReconcileAdoptsFlipWithoutRePut() async throws {
        fixture.satellite.screenSupported = true
        fixture.satellite.allowScreen = false
        fixture.satellite.screenDenyReason = "disabledByHost"

        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        let conn = try XCTUnwrap(fixture.network.wifi.get(fixture.serverId))
        XCTAssertFalse(conn.screenGranted)
        XCTAssertEqual(conn.screenDenyReason, "disabledByHost")
        XCTAssertEqual(fixture.satellite.sessionPuts.count, 1)

        var grantChanges: [(Bool, String?)] = []
        fixture.network.wifi.onScreenGrantChanged = { _, granted, reason in
            grantChanges.append((granted, reason))
        }

        // Host enables screen and bumps topology epoch; reconcile adopts the
        // new grant WITHOUT re-PUTting the session.
        fixture.satellite.toggleAllowScreen(true)
        await fixture.network.wifi.runReconcile(conn)

        XCTAssertTrue(conn.screenGranted)
        XCTAssertNil(conn.screenDenyReason)
        XCTAssertEqual(fixture.satellite.sessionPuts.count, 1, "reconcile must not re-PUT for a screen grant flip")
        XCTAssertEqual(grantChanges.count, 1)
        XCTAssertEqual(grantChanges.first?.0, true)

        // Flip back off: grant revokes, card stays shown for this run.
        fixture.satellite.toggleAllowScreen(false, denyReason: "disabledByHost")
        await fixture.network.wifi.runReconcile(conn)

        XCTAssertFalse(conn.screenGranted)
        XCTAssertEqual(conn.screenDenyReason, "disabledByHost")
        XCTAssertTrue(fixture.network.wifi.screenGrants.showsPlayCard(for: fixture.serverId))
        XCTAssertEqual(fixture.satellite.sessionPuts.count, 1)
    }

    // MARK: - Protocol 6 UDP: 4-byte heartbeat & 0x0018 SCREEN_STATE

    func testHeartbeatCarriesScreenEpochWhenGrantedAndScreenStateNoticeDeliversEpoch() async throws {
        fixture.satellite.screenSupported = true
        fixture.satellite.allowScreen = true
        fixture.satellite.screenEpoch = 42

        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        let conn = try XCTUnwrap(fixture.network.wifi.get(fixture.serverId))

        // Fetch /api/screen to set lastScreenEpoch = 42.
        let screen = await fixture.network.wifi.screenRestGateway.fetchScreen(for: fixture.serverId)
        XCTAssertEqual(screen.httpStatus, 200)
        XCTAssertEqual(screen.epoch, 42)
        XCTAssertEqual(conn.lastScreenEpoch, 42)

        // Next heartbeat carries 4-byte big-endian 42.
        let expectedPayload = Data([0x00, 0x00, 0x00, 0x2A])
        let sawEpochHeartbeat = await fixture.waitUntil(timeout: 8) {
            self.fixture.satellite.frames.contains {
                $0.opcode == FakeSatelliteOpcode.heartbeat && $0.payload == expectedPayload
            }
        }
        XCTAssertTrue(sawEpochHeartbeat, "protocol 6 heartbeat must carry 4-byte screenEpoch when screen is granted")

        // Server pushes 0x0018 SCREEN_STATE with epoch 99.
        var noticedEpoch: UInt32?
        fixture.network.wifi.onScreenEpochNoticed = { _, epoch in
            noticedEpoch = epoch
        }
        let sent = fixture.satellite.sendScreenStateNotice(epoch: 99)
        XCTAssertTrue(sent)

        let delivered = await fixture.waitUntil(timeout: 5) { noticedEpoch == 99 }
        XCTAssertTrue(delivered)
        XCTAssertEqual(conn.lastScreenEpoch, 42, "lastScreenEpoch advances only when GET /api/screen is read")
        let updated = await fixture.network.wifi.screenRestGateway.fetchScreen(for: fixture.serverId)
        XCTAssertEqual(updated.epoch, 99)
        XCTAssertEqual(conn.lastScreenEpoch, 99)
    }

    // MARK: - /api/screen sparse writes, DELETE app, /api/screen/targets

    func testSparseScreenWriteOmitsNilFieldsAndHandlesDeleteAndTargetsPolling() async throws {
        fixture.satellite.screenSupported = true
        fixture.satellite.allowScreen = true
        fixture.satellite.screenTargetsJSON = """
        {"searching":false,"targets":[{"id":"cast-1","name":"Living room TV","kind":"cast","ready":true}]}
        """

        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        let initialScreenSettled = await fixture.waitUntil(timeout: 5) {
            self.fixture.container.screen.snapshot(for: self.fixture.serverId).state != nil
        }
        XCTAssertTrue(initialScreenSettled)

        // Sparse write asking for "self" without viewer or keep must fail with HTTP 400.
        let rejected = await fixture.network.wifi.screenRestGateway.writeScreen(
            for: fixture.serverId,
            request: ScreenWriteRequest(audio: "self"),
            acceptLanguage: "de-DE"
        )
        XCTAssertEqual(rejected.httpStatus, 400)
        XCTAssertEqual(fixture.satellite.lastScreenAcceptLanguage, "de-DE")

        // Valid sparse write with ONLY audio="none" must omit app, video, viewer, keep.
        let write = ScreenWriteRequest(audio: "none")
        let response = await fixture.network.wifi.screenRestGateway.writeScreen(
            for: fixture.serverId,
            request: write,
            acceptLanguage: "bs-BA"
        )
        XCTAssertEqual(response.httpStatus, 200)
        XCTAssertEqual(fixture.satellite.lastScreenAcceptLanguage, "bs-BA")

        let post = try XCTUnwrap(fixture.satellite.screenPosts.last)
        XCTAssertEqual(post["audio"] as? String, "none")
        XCTAssertNil(post["app"], "nil sparse fields must be omitted")
        XCTAssertNil(post["video"], "nil sparse fields must be omitted")
        XCTAssertNil(post["viewer"], "nil sparse fields must be omitted")
        XCTAssertNil(post["keep"], "nil sparse fields must be omitted")

        // DELETE /api/screen/apps/{id}.
        let closed = await fixture.network.wifi.screenRestGateway.closeScreenApp("steamBigPicture", on: fixture.serverId)
        XCTAssertEqual(closed.httpStatus, 200)
        XCTAssertEqual(fixture.satellite.screenDeletes, ["steamBigPicture"])

        // DELETE desktop rejected with 400.
        let desktopClose = await fixture.network.wifi.screenRestGateway.closeScreenApp("desktop", on: fixture.serverId)
        XCTAssertEqual(desktopClose.httpStatus, 400)

        await assertTargetsPollingDeliversUpdates()
    }

    /// The cast controller asks at once, and again when its ticker says two seconds went by.
    private func assertTargetsPollingDeliversUpdates() async {
        let ticker = ManualTicker()
        let cast = ScreenCastController(restGateway: fixture.network.wifi.screenRestGateway, makeTicker: { ticker })
        let (updates, continuation) = AsyncStream.makeStream(of: ScreenTargetsResponse.self)
        cast.startTargetPolling(for: fixture.serverId) { continuation.yield($0) }
        var answers = updates.makeAsyncIterator()
        let first = await answers.next()
        await ticker.started()
        XCTAssertEqual(ticker.starts, [ScreenCastController.targetPollSeconds])
        ticker.fire()
        let second = await answers.next()
        cast.cancelTargetPolling(for: fixture.serverId)
        XCTAssertEqual(first?.searching, false)
        XCTAssertEqual(first?.targets.first?.name, "Living room TV")
        XCTAssertEqual(second?.targets.first?.name, "Living room TV")
    }

    // MARK: - ScreenGrantStore persistence & revocation

    func testScreenGrantStorePersistsAppsAndHidesRevokedCardOnlyAfterRestart() throws {
        let defaults = try TestDefaults.fresh(self)
        let store1 = ScreenGrantStore(defaults: defaults)
        let id = "wifi:pc-1"

        XCTAssertFalse(store1.showsPlayCard(for: id))
        store1.recordGrant(true, for: id)
        store1.recordApps([
            ScreenAppDto(id: "desktop", kind: "desktop", name: "Desktop", running: true),
            ScreenAppDto(id: "steam", kind: "steamBigPicture", name: "Steam Big Picture", running: false)
        ], for: id)
        XCTAssertTrue(store1.showsPlayCard(for: id))
        XCTAssertEqual(store1.rememberedApps(for: id).count, 2)

        // Revoking hides after restart, but keeps the card in view for this run.
        store1.recordGrant(false, for: id)
        XCTAssertTrue(store1.showsPlayCard(for: id))

        // Fresh store simulates Dish restart: revoked card is gone.
        let store2 = ScreenGrantStore(defaults: defaults)
        XCTAssertFalse(store2.showsPlayCard(for: id))

        // Re-grant + migrate id + restart keeps remembered grant and apps.
        store2.recordGrant(true, for: id)
        store2.migrate(from: id, to: "wifi:pc-2")
        let store3 = ScreenGrantStore(defaults: defaults)
        XCTAssertFalse(store3.showsPlayCard(for: id))
        XCTAssertTrue(store3.showsPlayCard(for: "wifi:pc-2"))
        XCTAssertEqual(store3.rememberedApps(for: "wifi:pc-2").count, 2)
    }

    // MARK: - Overlay auto-dismiss interaction reset & modal suspension

    func testOverlayAutoDismissExtendsOnInteractionAndSuspendsWhileModalOpen() async throws {
        let overlay = fixture.container.playOverlay
        overlay.autoHideDuration = 0.8
        overlay.bindActivePicture { true }

        overlay.summon()
        XCTAssertTrue(overlay.isOverlayVisible)

        // Repeated interactions extend the deadline well past the initial 0.8 s window.
        try await Task.sleep(nanoseconds: 350_000_000)
        overlay.noteInteraction()
        try await Task.sleep(nanoseconds: 300_000_000)
        overlay.noteInteraction()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(overlay.isOverlayVisible, "Overlay interaction must extend auto-dismiss deadline")

        // Opening a child sheet/popover pauses auto-dismiss past the idle timeout.
        overlay.openSubmenu(.quickSettings, from: .quickSettings)
        try await Task.sleep(nanoseconds: 950_000_000)
        XCTAssertTrue(overlay.isOverlayVisible, "Child modal open must suspend overlay auto-dismiss")

        // Closing the child modal resumes a fresh full countdown, then auto-dismisses when idle.
        overlay.closeSubmenu(.quickSettings)
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertTrue(overlay.isOverlayVisible, "Closing child modal must arm a fresh countdown")

        let dismissed = await fixture.waitUntil(timeout: 3) { !overlay.isOverlayVisible }
        XCTAssertTrue(dismissed, "Overlay must auto-dismiss once idle after modal closes")
    }
}
