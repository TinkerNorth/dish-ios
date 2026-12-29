// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Regression tests covering unexpected session drops (Finding #9),
/// `stopStreaming` semantics (Finding #13), cross-PC picture handoff
/// (Finding #14), and `PlayCover` Mouse / closePlay / pill auto-hide (Finding #17).
@MainActor
final class ScreenSessionRegressionTests: XCTestCase {

    private var fixture: SatelliteModelFixture!
    private var secondSatellite: FakeSatellite!
    private var secondServer: DiscoveredServer!

    override func setUp() async throws {
        fixture = try SatelliteModelFixture(self)
        fixture.satellite.screenSupported = true
        fixture.satellite.soundSupported = true
        fixture.satellite.allowScreen = true
        fixture.model.screen.enableAudioHardware = false
    }

    override func tearDown() async throws {
        secondSatellite?.stop()
        secondSatellite = nil
        secondServer = nil
        fixture?.tearDown()
        fixture = nil
    }

    func testUnexpectedSessionDropCleansUpPictureMediaAndNowPlaying() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        let hostSalt = String(repeating: "11", count: 16)
        fixture.satellite.screenPostHandler = Self.makePictureHandler(hostSalt: hostSalt, streamId: 31)

        var events: [ScreenUiEvent] = []
        fixture.model.screen.onEvent = { events.append($0) }

        await fixture.model.screen.pressAppTile(appId: "desktop", on: fixture.serverId, cardStaysInView: false)
        XCTAssertEqual(fixture.model.screen.activePicturePcId, fixture.serverId)
        XCTAssertNotNil(fixture.model.screen.mediaClients[fixture.serverId])

        // Unexpected heartbeat death must immediately notify ScreenSessionManager.
        fixture.network.wifi.handleDead(fixture.serverId)
        XCTAssertNil(fixture.model.screen.activePicturePcId)
        XCTAssertNil(fixture.model.screen.activeSoundPcId)
        XCTAssertNil(fixture.model.screen.mediaClients[fixture.serverId])
        XCTAssertTrue(events.contains(.closePictureSurface(pcId: fixture.serverId)))
    }

    func testHandleCloseAndTerminalAuthNotifyScreenSessionManager() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        let hostSalt = String(repeating: "22", count: 16)
        fixture.satellite.screenPostHandler = Self.makePictureHandler(hostSalt: hostSalt, streamId: 32)

        await fixture.model.screen.pressAppTile(appId: "desktop", on: fixture.serverId, cardStaysInView: false)
        XCTAssertEqual(fixture.model.screen.activePicturePcId, fixture.serverId)

        // Close-notify (kicked) tears down picture and media client.
        fixture.network.wifi.handleClose(fixture.serverId, reasonByte: CloseReason.kicked.rawValue)
        XCTAssertNil(fixture.model.screen.activePicturePcId)
        XCTAssertNil(fixture.model.screen.mediaClients[fixture.serverId])

        // Reconnect and test terminal auth revocation.
        fixture.model.connect(fixture.serverId)
        let back = await fixture.waitUntil(timeout: 5) {
            self.fixture.network.wifi.get(self.fixture.serverId)?.state == .live
        }
        XCTAssertTrue(back)
        await fixture.model.screen.pressAppTile(appId: "desktop", on: fixture.serverId, cardStaysInView: false)
        XCTAssertEqual(fixture.model.screen.activePicturePcId, fixture.serverId)

        fixture.network.wifi.handleTerminalAuth(fixture.serverId, loud: false)
        XCTAssertNil(fixture.model.screen.activePicturePcId)
        XCTAssertNil(fixture.model.screen.mediaClients[fixture.serverId])
    }

    func testStopStreamingStopsOtherDevicePictureAndSelfCastWithDeviceSound() async throws {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        // Case 1: Another device is showing the picture -> Stop must still send {"video":"none"}.
        fixture.satellite.screenStateJSON = """
        {"epoch":10,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
         "app":{"id":"desktop","state":"running"},
         "video":{"on":"other"},
         "audio":{"on":"other","route":"picture"},
         "stream":null,"ended":null}
        """
        _ = await fixture.model.screen.refreshScreenState(for: fixture.serverId)
        await fixture.model.screen.stopStreaming(on: fixture.serverId)
        let otherStop = try XCTUnwrap(fixture.satellite.screenPosts.last)
        XCTAssertEqual(otherStop["video"] as? String, "none")
        XCTAssertNil(otherStop["audio"])

        // Case 2: Self-cast picture on TV + "Sound here" (route == "device") -> Stop sends BOTH video:"none" AND audio:"none".
        fixture.satellite.screenStateJSON = """
        {"epoch":11,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
         "app":{"id":"desktop","state":"running"},
         "video":{"on":"cast","target":"cast:tv","name":"Living room TV","sentBy":"self"},
         "audio":{"on":"self","route":"device"},
         "stream":null,"ended":null}
        """
        _ = await fixture.model.screen.refreshScreenState(for: fixture.serverId)
        await fixture.model.screen.stopStreaming(on: fixture.serverId)
        let castStop = try XCTUnwrap(fixture.satellite.screenPosts.last)
        XCTAssertEqual(castStop["video"] as? String, "none")
        XCTAssertEqual(castStop["audio"] as? String, "none")
    }

    func testCrossPcHandoffStopsFirstPcPictureWhenStartingSecondPcPictureOrSound() async throws {
        let liveA = await fixture.connectPaired()
        XCTAssertTrue(liveA)
        let secondId = try await connectSecondSatellite()

        let saltA = String(repeating: "a1", count: 16)
        let saltB = String(repeating: "b2", count: 16)
        fixture.satellite.screenPostHandler = Self.makePictureHandler(hostSalt: saltA, streamId: 41, muted: true)
        secondSatellite.screenPostHandler = Self.makeSoundAloneHandler(hostSalt: saltB, streamId: 42)

        // Start muted picture on PC A (activePicturePcId == A, activeSoundPcId == nil).
        await fixture.model.screen.pressAppTile(appId: "desktop", on: fixture.serverId, cardStaysInView: false)
        XCTAssertEqual(fixture.model.screen.activePicturePcId, fixture.serverId)
        XCTAssertNil(fixture.model.screen.activeSoundPcId)

        // Start sound alone on PC B -> must stop PC A's picture via {"video":"none"}!
        await fixture.model.screen.setSoundHere(true, on: secondId)
        XCTAssertEqual(fixture.satellite.screenPosts.last?["video"] as? String, "none")
        XCTAssertNil(fixture.model.screen.activePicturePcId)
        XCTAssertEqual(fixture.model.screen.activeSoundPcId, secondId)
    }

    func testMouseOverLivePictureAimsSessionPointerAndClosePlayStopsPictureOnce() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        let hostSalt = String(repeating: "55", count: 16)
        fixture.satellite.screenPostHandler = Self.makePictureHandler(hostSalt: hostSalt, streamId: 51)

        await fixture.model.screen.pressAppTile(appId: "desktop", on: fixture.serverId, cardStaysInView: false)
        fixture.model.openPlay(.picture)
        XCTAssertEqual(fixture.model.screen.activePicturePcId, fixture.serverId)

        // Switching to Mouse over a live picture (0 bound controllers) must aim the PC's session pointer!
        fixture.model.openPlay(.mouse)
        XCTAssertEqual(fixture.model.playFacts?.screen, .mouse)
        XCTAssertEqual(fixture.model.playFacts?.targetConnectionId, fixture.serverId)
        XCTAssertEqual(fixture.network.wifi.get(fixture.serverId)?.sessionPointerActive, true)

        // Switching back to Picture clears sessionPointerActive.
        fixture.model.openPlay(.picture)
        XCTAssertEqual(fixture.network.wifi.get(fixture.serverId)?.sessionPointerActive, false)

        // Pill menu open prevents auto-hide of a summoned overlay until dismissed.
        fixture.model.summonPictureOverlay()
        fixture.model.setPicturePillMenuOpen(true)
        XCTAssertFalse(fixture.model.screen.picturePillHidden)
        fixture.model.setPicturePillMenuOpen(false)

        // Non-Back cover dismissal (`closePlay()`) stops the active picture stream once.
        let postsBefore = fixture.satellite.screenPosts.count
        fixture.model.closePlay()
        let stopped = await fixture.waitUntil(timeout: 5) {
            self.fixture.satellite.screenPosts.count > postsBefore
                && self.fixture.satellite.screenPosts.last?["video"] as? String == "none"
        }
        XCTAssertTrue(stopped)
        XCTAssertEqual(fixture.satellite.screenPosts.count, postsBefore + 1, "closePlay must send exactly one video:none stop")
    }

    func testD96ZeroChromeAtRestOverlayAutoDismissAndPause() async throws {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        fixture.model.screen.overlayAutoHideDuration = 0.12
        fixture.satellite.screenPostHandler = Self.makeSteamPictureHandler(hostSalt: String(repeating: "66", count: 16), streamId: 61)

        await fixture.model.screen.pressAppTile(appId: "steamBigPicture", on: fixture.serverId, cardStaysInView: false)
        XCTAssertFalse(fixture.model.screen.pictureOverlayVisible, "D-96: zero chrome at rest on open")

        fixture.model.togglePictureOverlay()
        XCTAssertTrue(fixture.model.screen.pictureOverlayVisible)
        let dismissed = await fixture.waitUntil(timeout: 3) { !self.fixture.model.screen.pictureOverlayVisible }
        XCTAssertTrue(dismissed, "overlay must auto-dismiss after inactivity")

        fixture.model.summonPictureOverlay()
        fixture.model.setPictureOverlayPaused(true)
        try await Task.sleep(nanoseconds: 220_000_000)
        XCTAssertTrue(fixture.model.screen.pictureOverlayVisible, "overlay must stay open while dialog is active")
        fixture.model.setPictureOverlayPaused(false)
        let dismissedAfterResume = await fixture.waitUntil(timeout: 3) { !self.fixture.model.screen.pictureOverlayVisible }
        XCTAssertTrue(dismissedAfterResume)
    }

    func testD96TwoStageCloseAppTimeoutForceCloseAndDesktopRefusal() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        let hostSalt = String(repeating: "66", count: 16)
        fixture.model.screen.closeAppWatchDuration = 0.15
        fixture.satellite.screenPostHandler = Self.makeSteamPictureHandler(hostSalt: hostSalt, streamId: 61)
        fixture.satellite.screenDeleteAppForceHandler = Self.makeTwoStageDeleteHandler(hostSalt: hostSalt, streamId: 61)

        await fixture.model.screen.pressAppTile(appId: "steamBigPicture", on: fixture.serverId, cardStaysInView: false)
        await fixture.model.screen.closeApp("desktop", on: fixture.serverId)
        await fixture.model.screen.forceCloseApp("desktop", on: fixture.serverId)
        XCTAssertTrue(fixture.satellite.screenDeletes.isEmpty, "Desktop must never emit DELETE /api/screen/apps/desktop")

        await fixture.model.screen.closeApp("steamBigPicture", on: fixture.serverId)
        XCTAssertEqual(fixture.satellite.screenDeletes, ["steamBigPicture"])
        XCTAssertTrue(fixture.satellite.screenForceDeletes.isEmpty)
        let timedOut = await fixture.waitUntil(timeout: 3) {
            self.fixture.model.screen.snapshot(for: self.fixture.serverId).stillRunningAppId == "steamBigPicture"
        }
        XCTAssertTrue(timedOut, "app still running after grace window must surface Force close")
        await fixture.model.screen.forceCloseApp("steamBigPicture", on: fixture.serverId)
        XCTAssertEqual(fixture.satellite.screenForceDeletes, ["steamBigPicture"])
    }

    private nonisolated static func makeTwoStageDeleteHandler(
        hostSalt: String,
        streamId: UInt32
    ) -> @Sendable (String, Bool) -> (status: Int, body: String) {
        { appId, force in
            if appId == "desktop" {
                return (400, #"{"error":"cannotCloseDesktop"}"#)
            }
            if force {
                return (200, FakeSatelliteRest.defaultScreenJSON(epoch: 9))
            }
            let stillClosing = """
            {"epoch":7,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true},
              {"id":"steamBigPicture","kind":"steamBigPicture","name":"Steam Big Picture","running":true,"closing":true}],
             "app":{"id":"steamBigPicture","state":"running"},"video":{"on":"self"},"audio":{"on":"self","route":"picture"},
             "stream":{"id":\(streamId),"port":9880,"salt":"\(hostSalt)","viewerTag":"","aead":"chacha20poly1305",
                       "video":{"codec":"hevc","width":1920,"height":1080,"fps":60},"reportEveryFrames":1},"ended":null}
            """
            return (200, stillClosing)
        }
    }

    func testReconnectAndImmediatePressAppTileIsDeterministicAcrossRepeatedCycles() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        let hostSalt = String(repeating: "77", count: 16)
        fixture.satellite.screenPostHandler = Self.makePictureHandler(hostSalt: hostSalt, streamId: 71)
        for _ in 0 ..< 5 {
            fixture.network.wifi.handleClose(fixture.serverId, reasonByte: CloseReason.kicked.rawValue)
            XCTAssertNil(fixture.model.screen.activePicturePcId)
            fixture.model.connect(fixture.serverId)
            let back = await fixture.waitUntil(timeout: 5) {
                self.fixture.network.wifi.get(self.fixture.serverId)?.state == .live
            }
            XCTAssertTrue(back)
            await fixture.model.screen.pressAppTile(appId: "desktop", on: fixture.serverId, cardStaysInView: false)
            XCTAssertEqual(fixture.model.screen.activePicturePcId, fixture.serverId)
        }
    }
}

private extension ScreenSessionRegressionTests {

    nonisolated static func makeSteamPictureHandler(
        hostSalt: String,
        streamId: UInt32
    ) -> @Sendable ([String: Any]) -> (status: Int, body: String) {
        { body in
            let video = body["video"] as? String ?? "self"
            let viewer = body["viewer"] as? [String: Any]
            let viewerSaltHex = viewer?["salt"] as? String ?? ""
            let tag = hexToBytes(viewerSaltHex).map { MediaCrypto.viewerTagHex(viewerSalt: $0) } ?? ""
            if video == "self" {
                let json = """
                {"epoch":5,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true},
                  {"id":"steamBigPicture","kind":"steamBigPicture","name":"Steam Big Picture","running":true}],
                 "app":{"id":"steamBigPicture","state":"running"},
                 "video":{"on":"self"},"audio":{"on":"self","route":"picture"},
                 "stream":{"id":\(streamId),"port":9880,"salt":"\(hostSalt)","viewerTag":"\(tag)","aead":"chacha20poly1305",
                           "video":{"codec":"hevc","width":1920,"height":1080,"fps":60},"reportEveryFrames":1},
                 "ended":null}
                """
                return (200, json)
            }
            return (200, FakeSatelliteRest.defaultScreenJSON(epoch: 6))
        }
    }

    func connectSecondSatellite() async throws -> String {
        let sat = try FakeSatellite(machineId: "fake-pc-second", identity: fixture.satellite.identity)
        sat.screenSupported = true
        sat.soundSupported = true
        sat.allowScreen = true
        let ports = try sat.start()
        try sat.requireHTTPSTransport()
        secondSatellite = sat

        let keyHex = String(repeating: "7c", count: 32)
        sat.pairingKeyHex = keyHex
        let server = DiscoveredServer(
            name: "Office PC",
            ip: "127.0.0.1",
            udpPort: Int(ports.udp),
            pairPort: Int(ports.rest),
            httpPort: Int(ports.rest),
            machineId: sat.machineId
        )
        secondServer = server
        let id = WifiConnection.idFor(server)
        fixture.keyStore.setPairingKeyHex(keyHex, for: id)
        fixture.network.wifi.store.remember(server)
        fixture.network.wifi.refreshRemembered()
        fixture.network.wifi.connect(to: server, intent: .userInitiated)
        let connected = await fixture.waitUntil(timeout: 5) {
            self.fixture.network.wifi.get(id)?.state == .live
        }
        XCTAssertTrue(connected)
        return id
    }

    nonisolated static func makePictureHandler(
        hostSalt: String,
        streamId: UInt32,
        muted: Bool = false
    ) -> @Sendable ([String: Any]) -> (status: Int, body: String) {
        { body in
            let video = body["video"] as? String ?? "self"
            let viewer = body["viewer"] as? [String: Any]
            let viewerSaltHex = viewer?["salt"] as? String ?? ""
            let tag = hexToBytes(viewerSaltHex).map { MediaCrypto.viewerTagHex(viewerSalt: $0) } ?? ""
            if video == "self" {
                let audioJSON = muted ? #"{"on":"none","route":"none"}"# : #"{"on":"self","route":"picture"}"#
                let json = """
                {"epoch":5,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
                 "app":{"id":"desktop","state":"running"},
                 "video":{"on":"self"},
                 "audio":\(audioJSON),
                 "stream":{"id":\(streamId),"port":9880,"salt":"\(hostSalt)","viewerTag":"\(tag)","aead":"chacha20poly1305",
                           "video":{"codec":"hevc","width":1920,"height":1080,"fps":60},"reportEveryFrames":1},
                 "ended":null}
                """
                return (200, json)
            }
            return (200, FakeSatelliteRest.defaultScreenJSON(epoch: 6))
        }
    }

    nonisolated static func makeSoundAloneHandler(
        hostSalt: String,
        streamId: UInt32
    ) -> @Sendable ([String: Any]) -> (status: Int, body: String) {
        { body in
            let audio = body["audio"] as? String ?? "none"
            let viewer = body["viewer"] as? [String: Any]
            let viewerSaltHex = viewer?["salt"] as? String ?? ""
            let tag = hexToBytes(viewerSaltHex).map { MediaCrypto.viewerTagHex(viewerSalt: $0) } ?? ""
            if audio == "self" {
                let json = """
                {"epoch":3,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
                 "app":{"id":"desktop","state":"running"},
                 "video":{"on":"none"},
                 "audio":{"on":"self","route":"device"},
                 "stream":{"id":\(streamId),"port":9880,"salt":"\(hostSalt)","viewerTag":"\(tag)","aead":"chacha20poly1305",
                           "audio":{"codec":"opus","channels":2,"sampleRate":48000,"frameUs":5000},"reportEveryFrames":1},
                 "ended":null}
                """
                return (200, json)
            }
            return (200, FakeSatelliteRest.defaultScreenJSON(epoch: 4))
        }
    }
}
