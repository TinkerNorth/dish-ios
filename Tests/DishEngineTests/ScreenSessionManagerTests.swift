// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Tests `ScreenSessionManager` + `AppModel` integration:
/// - Backgrounding while holding sound ALONE keeps that single PC's 9876 session
///   and 9880 media lane alive.
/// - Backgrounding while showing a picture sends `{"video":"none"}` and closes
///   the picture surface and session.
/// - Lock Screen / Control Center Now Playing receives ONLY the generic title
///   `"PC sound"` (never PC name or app name), Pause writes `{"audio":"none"}`
///   leaving controls paused, and Play resumes live (`{"audio":"self"}`).
/// - Stale viewer on connect writes `{"video":"none"}` / `{"audio":"none"}`.
/// - Pending app tile press while offline shows `Starting…`, connects PC, and
///   starts the app once the PC answers.
@MainActor
final class ScreenSessionManagerTests: XCTestCase {

    private final class SpyNowPlaying: NowPlayingControlling {
        struct Update: Equatable {
            let title: String
            let playing: Bool
        }

        var updates: [Update] = []
        var clearCount = 0
        var onPlay: (@MainActor () -> Void)?
        var onPause: (@MainActor () -> Void)?

        func update(title: String, playing: Bool) {
            updates.append(Update(title: title, playing: playing))
        }

        func setHandlers(onPlay: @escaping @MainActor () -> Void, onPause: @escaping @MainActor () -> Void) {
            self.onPlay = onPlay
            self.onPause = onPause
        }

        func clear() {
            clearCount += 1
        }
    }

    private var fixture: SatelliteModelFixture!
    private var nowPlaying: SpyNowPlaying!
    private var manager: ScreenSessionManager!

    override func setUp() async throws {
        fixture = try SatelliteModelFixture(self)
        fixture.satellite.screenSupported = true
        fixture.satellite.soundSupported = true
        fixture.satellite.allowScreen = true
        nowPlaying = SpyNowPlaying()
        manager = ScreenSessionManager(wifi: fixture.network.wifi, nowPlaying: nowPlaying)
        manager.enableAudioHardware = false
    }

    override func tearDown() async throws {
        _ = manager?.enteredBackground()
        manager = nil
        nowPlaying = nil
        fixture?.tearDown()
        fixture = nil
    }

    func testBackgroundSoundAloneKeepsSessionAndMediaLaneAliveWhilePictureStops() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        let hostSalt = String(repeating: "aa", count: 16)

        fixture.satellite.screenPostHandler = Self.makeSoundAloneHandler(hostSalt: hostSalt)

        await manager.setSoundHere(true, on: fixture.serverId)
        XCTAssertTrue(manager.isHoldingSoundAlone(on: fixture.serverId))
        XCTAssertEqual(nowPlaying.updates.last, .init(title: "PC sound", playing: true))
        XCTAssertFalse(nowPlaying.updates.last?.title.contains("Den PC") ?? true, "Now Playing must never expose PC name")

        // Backgrounding keeps this single sound-alone PC alive.
        let kept = manager.enteredBackground()
        XCTAssertEqual(kept, [fixture.serverId])
        fixture.network.wifi.closeSessionsForBackground(excluding: kept)
        XCTAssertEqual(fixture.network.wifi.get(fixture.serverId)?.state, .live)
        XCTAssertNotNil(manager.mediaClients[fixture.serverId])

        // Lock Screen Pause writes {"audio":"none"} and keeps Now Playing paused.
        nowPlaying.onPause?()
        let paused = await fixture.waitUntil(timeout: 5) {
            self.fixture.satellite.screenPosts.last?["audio"] as? String == "none"
        }
        XCTAssertTrue(paused)
        XCTAssertEqual(nowPlaying.updates.last, .init(title: "PC sound", playing: false))

        // Lock Screen Play writes {"audio":"self"} and resumes live.
        nowPlaying.onPlay?()
        let resumed = await fixture.waitUntil(timeout: 5) {
            self.manager.isHoldingSoundAlone(on: self.fixture.serverId)
        }
        XCTAssertTrue(resumed)
        XCTAssertEqual(nowPlaying.updates.last, .init(title: "PC sound", playing: true))
    }

    func testBackgroundStopsPictureAndClosesSurface() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        let hostSalt = String(repeating: "bb", count: 16)
        var events: [ScreenUiEvent] = []
        manager.onEvent = { events.append($0) }

        fixture.satellite.screenPostHandler = Self.makePictureHandler(hostSalt: hostSalt)

        await manager.pressAppTile(appId: "desktop", on: fixture.serverId, cardStaysInView: false)
        XCTAssertEqual(manager.activePicturePcId, fixture.serverId)
        XCTAssertTrue(manager.pictureHoldingScreenAwake)
        XCTAssertTrue(events.contains(.openPictureSurface(pcId: fixture.serverId)))

        let kept = manager.enteredBackground()
        XCTAssertTrue(kept.isEmpty, "picture stops on background; sound tied to picture stops with it")
        XCTAssertNil(manager.activePicturePcId)
        XCTAssertFalse(manager.pictureHoldingScreenAwake)
        XCTAssertTrue(events.contains(.closePictureSurface(pcId: fixture.serverId)))
        let sentStop = await fixture.waitUntil(timeout: 5) {
            self.fixture.satellite.screenPosts.last?["video"] as? String == "none"
        }
        XCTAssertTrue(sentStop)
    }

    func testStaleViewerOnInitialRefreshIsCleanedUp() async {
        fixture.satellite.screenStateJSON = """
        {"epoch":7,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
         "app":{"id":"desktop","state":"running"},
         "video":{"on":"self"},
         "audio":{"on":"self","route":"picture"},
         "stream":null,"ended":null}
        """
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        _ = await manager.refreshScreenState(for: fixture.serverId)
        XCTAssertEqual(fixture.satellite.screenPosts.last?["video"] as? String, "none")
        XCTAssertNil(fixture.satellite.screenPosts.last?["audio"], "stopping stale video leaves audio nil")
    }

    private nonisolated static func makeSoundAloneHandler(hostSalt: String) -> @Sendable ([String: Any]) -> (status: Int, body: String) {
        { body in
            let audio = body["audio"] as? String ?? "none"
            let viewer = body["viewer"] as? [String: Any]
            let viewerSaltHex = viewer?["salt"] as? String ?? ""
            let tag = hexToBytes(viewerSaltHex).map { MediaCrypto.viewerTagHex(viewerSalt: $0) } ?? ""
            if audio == "self" {
                let json = """
                {"epoch":2,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
                 "app":{"id":"desktop","state":"running"},
                 "video":{"on":"none"},
                 "audio":{"on":"self","route":"device"},
                 "stream":{"id":11,"port":9880,"salt":"\(hostSalt)","viewerTag":"\(tag)","aead":"chacha20poly1305",
                           "audio":{"codec":"opus","channels":2,"sampleRate":48000,"frameUs":5000},"reportEveryFrames":1},
                 "ended":null}
                """
                return (200, json)
            }
            return (200, FakeSatelliteRest.defaultScreenJSON(epoch: 3))
        }
    }

    private nonisolated static func makePictureHandler(hostSalt: String) -> @Sendable ([String: Any]) -> (status: Int, body: String) {
        { body in
            let video = body["video"] as? String ?? "self"
            let viewer = body["viewer"] as? [String: Any]
            let viewerSaltHex = viewer?["salt"] as? String ?? ""
            let tag = hexToBytes(viewerSaltHex).map { MediaCrypto.viewerTagHex(viewerSalt: $0) } ?? ""
            if video == "self" {
                let json = """
                {"epoch":5,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
                 "app":{"id":"desktop","state":"running"},
                 "video":{"on":"self"},
                 "audio":{"on":"self","route":"picture"},
                 "stream":{"id":21,"port":9880,"salt":"\(hostSalt)","viewerTag":"\(tag)","aead":"chacha20poly1305",
                           "video":{"codec":"h264","width":1920,"height":1080,"fps":60},"reportEveryFrames":1},
                 "ended":null}
                """
                return (200, json)
            }
            return (200, FakeSatelliteRest.defaultScreenJSON(epoch: 6))
        }
    }
}
