// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

@MainActor
private final class SpyNowPlaying: NowPlayingControlling {
    private(set) var updates: [(title: String, playing: Bool)] = []
    private(set) var clearCount = 0
    var onPlay: (@MainActor () -> Void)?
    var onPause: (@MainActor () -> Void)?

    func update(title: String, playing: Bool) {
        updates.append((title, playing))
    }

    func setHandlers(onPlay: @escaping @MainActor () -> Void, onPause: @escaping @MainActor () -> Void) {
        self.onPlay = onPlay
        self.onPause = onPause
    }

    func clear() {
        clearCount += 1
    }
}

/// Sub-millisecond headless unit tests for Wave-2 Screen Engine collaborators
/// over `FakeScreenRestGateway` (zero real sockets, TLS, or timers).
@MainActor
final class ScreenCoordinatorsUnitTests: XCTestCase {

    private struct FakeAudioOutput: AudioOutputInfoProviding {
        var channels: Int
        var deviceName: String

        func maxOutputChannels() -> Int {
            channels
        }

        func outputDeviceName() -> String {
            deviceName
        }
    }

    private struct FakeHardwareCaps: HardwareCapabilitiesProviding {
        var codecs: [String]
        var av1 = false
        var chroma444: Bool

        func supportsHardwareAv1() -> Bool {
            av1
        }

        func supportsHardwareChroma444() -> Bool {
            chroma444
        }

        func supportedVideoCodecs() -> [String] {
            codecs
        }
    }

    func testMultiStreamCoordinatorExecutesAllCreateLeaveAndErrorEffects() async {
        let gw = FakeScreenRestGateway()
        gw.v8ByPc["pc-1"] = true
        let coordinator = ScreenMultiStreamCoordinator(restGateway: gw)
        let spy = SpyScreenEffectExecutor()

        let offer = ScreenStreamOfferInfo(
            streamId: "77",
            numericStreamId: 77,
            port: 9880,
            salt: "aa",
            viewerTag: "bb",
            aead: "chacha20poly1305"
        )
        await coordinator.dispatch(
            .http201StreamCreated(offer: offer, displayId: "disp-1", audioRoute: .withStream),
            for: "pc-1",
            executor: spy
        )
        XCTAssertEqual(spy.events, ["openMedia:pc-1:77", "openPlay:pc-1", "autoBind:pc-1"])

        await coordinator.dispatch(.leaveRequested(keepSoundAlone: false), for: "pc-1", executor: spy)
        XCTAssertEqual(
            Array(spy.events.suffix(3)),
            ["teardown:pc-1", "closePlay:pc-1", "deleteV8:pc-1:77:false"]
        )

        var err403 = MultiStreamActionResponseDto()
        err403.ok = false
        err403.error = "denied"
        err403.httpStatus = 403
        err403.reachable = true
        err403.code = ProtocolConstants.authCodeScreenNotGranted
        await coordinator.recordHttpError(err403, operation: .createStream, for: "pc-1", executor: spy)
        XCTAssertEqual(
            Array(spy.events.suffix(3)),
            ["revokeGrant:pc-1", "teardown:pc-1", "closePlay:pc-1"]
        )

        var err409 = MultiStreamActionResponseDto()
        err409.ok = false
        err409.error = "busy"
        err409.httpStatus = 409
        err409.reachable = true
        err409.code = "LIMIT_REACHED"
        err409.fallbackAttachDisplayId = "disp-0"
        await coordinator.recordHttpError(err409, operation: .createStream, for: "pc-1", executor: spy)
        XCTAssertEqual(spy.events.last, "conflict:pc-1:LIMIT_REACHED")
        XCTAssertEqual(coordinator.pcSessionStates["pc-1"]?.joinConflict?.fallbackAttachDisplayId, "disp-0")
    }

    func testMultiStreamCoordinatorAdminStopAndPatchRollback() async {
        let gw = FakeScreenRestGateway()
        gw.v8ByPc["pc-1"] = true
        var failAck = MultiStreamActionResponseDto()
        failAck.ok = false
        failAck.error = "failed"
        failAck.httpStatus = 500
        failAck.reachable = true
        gw.patchStreamAck = failAck
        let coordinator = ScreenMultiStreamCoordinator(restGateway: gw)
        let spy = SpyScreenEffectExecutor()

        coordinator.recordRotatedV8StreamId("42", numericId: 42, for: "pc-1")
        _ = await coordinator.patchAudioRoute(
            .pcOnly,
            soundStrategy: nil,
            streamId: "42",
            acceptLanguage: nil,
            on: "pc-1",
            executor: spy
        )
        XCTAssertEqual(coordinator.activeAudioRouteByPc["pc-1"], .withStream, "failed PATCH must roll back optimistic route")

        let offer = ScreenStreamOfferInfo(streamId: "42", numericStreamId: 42, port: 9880, salt: "aa", viewerTag: "bb", aead: "a")
        await coordinator.dispatch(
            .http201StreamCreated(offer: offer, displayId: "d0", audioRoute: .withStream),
            for: "pc-1",
            executor: spy
        )
        coordinator.dispatchSync(.mediaStreamEnded(numericStreamId: 42, reason: .adminStopped), for: "pc-1", executor: spy)
        XCTAssertEqual(
            Array(spy.events.suffix(3)),
            ["teardown:pc-1", "closePlay:pc-1", "adminStopped:pc-1"]
        )
    }

    func testAudioRouteControllerUsesInjectedOutputInfoAndTracksSoundAlone() {
        let gw = FakeScreenRestGateway()
        let nowPlaying = SpyNowPlaying()
        let audio = ScreenAudioRouteController(
            restGateway: gw,
            nowPlaying: nowPlaying,
            audioOutput: FakeAudioOutput(channels: 6, deviceName: "Living Room AVR")
        )
        XCTAssertEqual(audio.maxOutputChannels, 6)
        XCTAssertEqual(audio.outputDeviceName, "Living Room AVR")

        var state = ScreenStateResponse()
        state.httpStatus = 200
        state.reachable = true
        state.video = ScreenVideoLocationDto(on: "none")
        state.audio = ScreenAudioLocationDto(on: "self", route: "device")
        audio.setActiveSound("pc-1")
        audio.syncNowPlaying()
        XCTAssertTrue(audio.isHoldingSoundAlone(on: "pc-1", state: state))
        XCTAssertEqual(audio.backgroundKeptConnectionIds { $0 == "pc-1" ? state : nil }, ["pc-1"])
        XCTAssertEqual(nowPlaying.updates.last?.playing, true)

        audio.clearForPc("pc-1", clearPendingAndLast: true)
        XCTAssertNil(audio.activeSoundPcId)
        XCTAssertEqual(nowPlaying.clearCount, 1)
    }

    func testCloseAndWatchCoordinatorThrottlesTelemetryAndTracksDiagnostics() {
        let clock = ManualNow()
        clock.date = Date(timeIntervalSince1970: 1000)
        let watch = ScreenAppCloseAndWatchCoordinator(now: clock.read, makeTicker: ManualTickers().make)

        var structuralCalls = 0
        let snap = PcScreenSnapshot(hasPicture: true)
        watch.applyIncomingStats(ScreenStreamStats(fps: 60, hasPicture: true), for: "pc-1", currentSnapshot: snap) { _, _, _ in
            structuralCalls += 1
        }
        XCTAssertEqual(structuralCalls, 0)
        XCTAssertEqual(watch.telemetry.stats(for: "pc-1").fps, 60)

        clock.date.addTimeInterval(0.2)
        watch.applyIncomingStats(ScreenStreamStats(fps: 58, hasPicture: true), for: "pc-1", currentSnapshot: snap) { _, _, _ in
            structuralCalls += 1
        }
        XCTAssertEqual(watch.telemetry.stats(for: "pc-1").fps, 60, "under 0.5 s interval must stay throttled")

        clock.date.addTimeInterval(0.4)
        watch.applyIncomingStats(ScreenStreamStats(fps: 55, hasPicture: true), for: "pc-1", currentSnapshot: snap) { _, _, _ in
            structuralCalls += 1
        }
        XCTAssertEqual(watch.telemetry.stats(for: "pc-1").fps, 55)

        let first = watch.diagnosticTrackers(for: "pc-1", lossPercent: 8.0, isActivePicture: true)
        XCTAssertEqual(first.startedSecondsAgo, 0, accuracy: 0.01)
        clock.date.addTimeInterval(12.0)
        watch.recordDecodeFailure(for: "pc-1", failed: true)
        let second = watch.diagnosticTrackers(for: "pc-1", lossPercent: 8.0, isActivePicture: true)
        XCTAssertEqual(second.startedSecondsAgo, 12.0, accuracy: 0.01)
        XCTAssertEqual(second.highLossDurationSeconds, 12.0, accuracy: 0.01)
        XCTAssertEqual(second.consecutiveDecodeFailures, 1)
    }

    func testCastControllerAndReconfiguratorRespectGatewayAndEtags() async {
        let gw = FakeScreenRestGateway()
        gw.v8ByPc["pc-1"] = true
        var libReply = ScreenLibraryResponse()
        libReply.httpStatus = 200
        libReply.reachable = true
        libReply.etag = "\"v1\""
        gw.libraryResponse = libReply
        let cast = ScreenCastController(restGateway: gw, makeTicker: ManualTickers().make)
        cast.setPreferredDestination("cast:tv1", on: "pc-1")
        let setOk = await cast.setCastOverlayMode(.pinned, on: "pc-1")
        XCTAssertTrue(setOk)
        XCTAssertEqual(cast.castOverlayModeByPc["pc-1"], .pinned)

        cast.evictDeadTarget("cast:tv1", for: "pc-1") { _ in }
        XCTAssertEqual(cast.preferredDestination(for: "pc-1"), "self")

        let reconfig = StreamSettingsReconfigurator(
            restGateway: gw,
            hardwareCaps: FakeHardwareCaps(codecs: ["hevc", "av1"], chroma444: true)
        )
        XCTAssertEqual(reconfig.supportedVideoCodecs, ["hevc", "av1"])
        _ = await reconfig.refreshLibrary(for: "pc-1", force: false, acceptLanguage: nil)
        _ = await reconfig.refreshLibrary(for: "pc-1", force: false, acceptLanguage: nil)
        XCTAssertNil(gw.libraryRequests[0].etag)
        XCTAssertEqual(gw.libraryRequests[1].etag, "\"v1\"")

        var chAck = MultiStreamActionResponseDto()
        chAck.ok = true
        chAck.httpStatus = 200
        chAck.reachable = true
        chAck.audioChannels = 6
        gw.patchStreamAck = chAck
        let ctx = StreamSettingsReconfigurator.ReconfigureContext(
            state: nil,
            v8StreamId: "99",
            legacyStreamId: nil,
            hasMediaClient: true,
            displayMetrics: ScreenDisplayMetrics(),
            acceptLanguage: nil
        )
        let outcome = await reconfig.applyLiveQuickSettings(.defaults, fastPath: .fastPath2, on: "pc-1", context: ctx)
        if case let .v8ChannelSwitch(channels) = outcome {
            XCTAssertEqual(channels, 6)
        } else {
            XCTFail("expected v8ChannelSwitch(6)")
        }
    }

    func testScreenSessionManagerFacadeRunsHeadlessOverFakeGateway() async {
        let gw = FakeScreenRestGateway()
        gw.linkInfoByPc["pc-offline"] = ScreenHostLinkInfo(hasLiveSession: false, screenGranted: false, pcName: "Den")
        let mgr = ScreenSessionManager(restGateway: gw)

        await mgr.pressAppTile(appId: "desktop", on: "pc-offline", cardStaysInView: false)
        XCTAssertEqual(mgr.snapshot(for: "pc-offline").pendingAppId, "desktop")
        XCTAssertEqual(gw.connectRequestedIds, ["pc-offline"])

        gw.v8ByPc["pc-v8"] = true
        var displaysReply = ScreenDisplaysResponseDto()
        displaysReply.httpStatus = 200
        displaysReply.reachable = true
        displaysReply.displays = [HostDisplayDto(id: "d0", name: "Primary", kind: "physical", width: 1920, height: 1080, refreshHz: 60)]
        gw.displaysResponse = displaysReply
        let displays = await mgr.refreshDisplays(for: "pc-v8")
        XCTAssertEqual(displays.displays.count, 1)
        XCTAssertEqual(mgr.pcSessionStates["pc-v8"]?.displays.first?.id, "d0")
    }
}

/// Protocol 8 open-failure, watch-task deallocation, and dropped-host teardown
/// regression tests for `ScreenSessionManager` and `ScreenSessionExecutor`.
@MainActor
final class ScreenSessionLifecycleRegressionTests: XCTestCase {
    private final class CountingHostBridge: ScreenHostBridge {
        var isSceneActive = true
        var currentLinkKind: ViewerLinkKind = .wifi
        var autoBoundSlotIds = ["pad-1"]
        private(set) var autoBindCallCount = 0

        func resolvedSettings(for _: String, appId _: String?) -> StreamQuickSettings {
            .defaults
        }

        func autoBindUnboundControllers(to _: String) -> [String] {
            autoBindCallCount += 1
            return autoBoundSlotIds
        }

        func pictureSessionEnded(for _: String) {}
        func resetPlayOverlay() {}
    }

    private func makeOpenV8Ack(streamId: String, viewerTag: String, audioChannels: Int) -> MultiStreamActionResponseDto {
        var ack = MultiStreamActionResponseDto()
        ack.ok = true
        ack.httpStatus = 201
        ack.reachable = true
        ack.streamId = streamId
        ack.displayId = "d0"
        ack.port = 9880
        ack.salt = String(repeating: "aa", count: 16)
        ack.viewerTag = viewerTag
        ack.aead = MediaAead.chacha20Poly1305.rawValue
        ack.audioChannels = audioChannels
        ack.video = ScreenStreamVideoDto(codec: "hevc", width: 1920, height: 1080, fps: 60)
        return ack
    }

    func testFailedMediaOpenNeverOpensDeadPlaySurface() async {
        let gw = FakeScreenRestGateway()
        gw.v8ByPc["pc-no-ip"] = true
        gw.linkInfoByPc["pc-no-ip"] = ScreenHostLinkInfo(hasLiveSession: true, screenGranted: true, hostIp: "", pcName: "EmptyHost")
        let bridge = CountingHostBridge()
        let mgr = ScreenSessionManager(restGateway: gw, hostBridge: bridge)
        var events: [ScreenUiEvent] = []
        mgr.onEvent = { events.append($0) }

        let offer = ScreenStreamOfferInfo(
            streamId: "88",
            numericStreamId: 88,
            port: 9880,
            salt: String(repeating: "aa", count: 16),
            viewerTag: "0011223344556677",
            aead: "chacha20poly1305",
            audioChannels: 2
        )
        await mgr.multiStream.dispatch(
            .http201StreamCreated(offer: offer, displayId: "d0", audioRoute: .withStream),
            for: "pc-no-ip",
            executor: mgr.executor
        )
        XCTAssertNil(mgr.activePicturePcId, "failed media open must not strand activePicturePcId")
        XCTAssertNil(mgr.activeSoundPcId, "failed media open must not strand activeSoundPcId")
        XCTAssertEqual(mgr.pcSessionStates["pc-no-ip"]?.ownership, ActiveMediaOwnership.none, "failed media open must reset v8 ownership")
        XCTAssertEqual(mgr.pcSessionStates["pc-no-ip"]?.isSelfStreaming, false)
        XCTAssertTrue(mgr.snapshot(for: "pc-no-ip").pictureFailedNotice)
        XCTAssertTrue(events.contains(.pictureFailed(pcId: "pc-no-ip")))
        XCTAssertFalse(
            events.contains(.openPictureSurface(pcId: "pc-no-ip")),
            "failed media open must never emit openPictureSurface"
        )
        XCTAssertEqual(bridge.autoBindCallCount, 0, "failed media open must not auto-bind controllers")
        let emittedAutoBind = events.contains { event in
            if case .controllersAutoBound = event {
                return true
            }
            return false
        }
        XCTAssertFalse(emittedAutoBind, "failed media open must not emit controllersAutoBound")
    }

    private final class WeakWatchRefs {
        weak var manager: ScreenSessionManager?
        weak var watch: ScreenAppCloseAndWatchCoordinator?
        weak var executor: ScreenSessionExecutor?
    }

    private func activatePictureWatch(into refs: WeakWatchRefs) async throws {
        let gw = FakeScreenRestGateway()
        gw.v8ByPc["pc-dealloc"] = true
        gw.pairingKeyByPc["pc-dealloc"] = Data(repeating: 0x33, count: 32)
        gw.linkInfoByPc["pc-dealloc"] = ScreenHostLinkInfo(
            hasLiveSession: true,
            screenGranted: true,
            hostIp: "127.0.0.1",
            pcName: "DeallocHost"
        )
        let mgr = ScreenSessionManager(restGateway: gw)
        mgr.enableAudioHardware = false
        refs.manager = mgr
        refs.watch = mgr.closeWatch
        refs.executor = mgr.executor

        let prepared = try XCTUnwrap(mgr.executor.makeMediaClient(for: "pc-dealloc"))
        mgr.mediaHost.installPreparedClient(prepared, for: "pc-dealloc")
        let ack = makeOpenV8Ack(streamId: "91", viewerTag: prepared.expectedViewerTag, audioChannels: 0)
        await mgr.multiStream.recordCreatedStream(ack: ack, for: "pc-dealloc", executor: mgr.executor)
        XCTAssertEqual(mgr.activePicturePcId, "pc-dealloc")
        XCTAssertTrue(mgr.closeWatch.isTelemetryTimerRunning)
    }

    func testScreenSessionManagerDeallocatesWithActivePictureWatch() async throws {
        let refs = WeakWatchRefs()
        try await activatePictureWatch(into: refs)
        XCTAssertNil(refs.manager, "ScreenSessionManager must deallocate without strong retain cycles")
        XCTAssertNil(refs.watch, "ScreenAppCloseAndWatchCoordinator must deallocate and cancel watch tasks")
        XCTAssertNil(refs.executor, "ScreenSessionExecutor must deallocate with ScreenSessionManager")
    }

    func testLeaveV8StreamTearsDownSoundNowPlayingAndTelemetryEvenWhenDeleteFails() async throws {
        let gw = FakeScreenRestGateway()
        gw.v8ByPc["pc-v8-drop"] = true
        gw.pairingKeyByPc["pc-v8-drop"] = Data(repeating: 0x44, count: 32)
        gw.linkInfoByPc["pc-v8-drop"] = ScreenHostLinkInfo(
            hasLiveSession: true,
            screenGranted: true,
            hostIp: "127.0.0.1",
            pcName: "DropHost"
        )
        gw.deleteStreamAck = MultiStreamActionResponseDto()
        gw.fetchScreenResponse = ScreenStateResponse()
        let nowPlaying = SpyNowPlaying()
        let mgr = ScreenSessionManager(restGateway: gw, nowPlaying: nowPlaying)
        mgr.enableAudioHardware = false

        let prepared = try XCTUnwrap(mgr.executor.makeMediaClient(for: "pc-v8-drop"))
        mgr.mediaHost.installPreparedClient(prepared, for: "pc-v8-drop")
        let ack = makeOpenV8Ack(streamId: "92", viewerTag: prepared.expectedViewerTag, audioChannels: 2)
        await mgr.multiStream.recordCreatedStream(ack: ack, for: "pc-v8-drop", executor: mgr.executor)

        XCTAssertEqual(mgr.activePicturePcId, "pc-v8-drop")
        XCTAssertEqual(mgr.activeSoundPcId, "pc-v8-drop")
        XCTAssertEqual(nowPlaying.updates.last?.playing, true)
        XCTAssertTrue(mgr.mediaHost.hasClient(for: "pc-v8-drop"))
        XCTAssertTrue(mgr.closeWatch.isTelemetryTimerRunning)

        await mgr.closePictureSurface(on: "pc-v8-drop")

        XCTAssertFalse(mgr.mediaHost.hasClient(for: "pc-v8-drop"))
        XCTAssertNil(mgr.activePicturePcId)
        XCTAssertNil(mgr.activeSoundPcId)
        XCTAssertNil(mgr.multiStream.activeV8Stream(for: "pc-v8-drop"))
        XCTAssertFalse(mgr.closeWatch.isTelemetryTimerRunning)
        XCTAssertGreaterThanOrEqual(nowPlaying.clearCount, 1)
        XCTAssertEqual(gw.deleteRequests.count, 1)
    }
}
