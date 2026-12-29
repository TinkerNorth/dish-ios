// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController
import XCTest
@testable import DishEngine

/// Round-3 engine parity tests covering Path B 403/429 classification, Protocol v8
/// REST models (`MS-IOS-01/02/04/08`, `B6`), surround downmix & single-owner live
/// audio switch recovery (`B3`, `APP-EDGE-08/09`), `PadFeed` zero-leak chords &
/// suppression (`LH-XPLAT-10`), `GameControllerInput` `isSnapshot` Siri Remote guard
/// (`APP-EDGE-03`), `DesktopVirtualMouseDriver` 0-Hz idle (`N3`), and `PlayOverlayStack`.
final class Round3EngineParityTests: XCTestCase {

    func testPairingClientClassifiesPathB403WindowClosedAnd429RateLimited() {
        let closed403 = PairResponse(ok: false, error: "pairingWindowClosed", httpStatus: 403, reachable: true)
        XCTAssertEqual(PairingClient.classify(closed403), .pairingWindowClosed)

        let closedByError = PairResponse(ok: false, error: "pairingWindowClosed", httpStatus: 200, reachable: true)
        XCTAssertEqual(PairingClient.classify(closedByError), .pairingWindowClosed)

        let rate429 = PairResponse(ok: false, retryAfterSec: 12, error: "rateLimited", httpStatus: 429, reachable: true)
        XCTAssertEqual(PairingClient.classify(rate429), .rateLimited(retryAfterSec: 12))

        let pinBurned = PairResponse(
            ok: false,
            pinBurned: true,
            retryAfterSec: 30,
            error: "pinBurned",
            httpStatus: 429,
            reachable: true
        )
        XCTAssertEqual(PairingClient.classify(pinBurned), .pinBurned(retryAfterSec: 30))
    }

    func testDisplaysResponseDecodesStructuredVirtualDisplayDriverObjectAndLegacyString() throws {
        let structuredJson = """
        {
          "displays": [
            {
              "id": "disp-0", "friendlyName": "Primary", "kind": "physical",
              "width": 2560, "height": 1440, "refreshHz": 144, "primary": true
            }
          ],
          "maxVirtualDisplays": 2,
          "activeVirtualDisplays": 0,
          "canCreateVirtualDisplay": false,
          "separateScreenReason": "driver_outdated",
          "virtualDisplayDriver": {
            "id": "satellite-display",
            "installed": true,
            "version": "1.1.0",
            "bundledVersion": "1.2.0",
            "versionState": "outdated",
            "maxRefreshHz": 240
          }
        }
        """
        let decoded = try JSONDecoder().decode(ScreenDisplaysResponseDto.self, from: Data(structuredJson.utf8))
        XCTAssertEqual(decoded.displays.count, 1)
        XCTAssertEqual(decoded.virtualDisplayDriverInfo?.versionState, .outdated)
        XCTAssertEqual(decoded.virtualDisplayDriverInfo?.bundledVersion, "1.2.0")
        XCTAssertEqual(decoded.canCreateVirtualDisplay, false)
        XCTAssertEqual(decoded.separateScreenReason, "driver_outdated")

        let legacyJson = #"{"displays":[],"virtualDisplayDriver":"idd-legacy"}"#
        let legacyDecoded = try JSONDecoder().decode(ScreenDisplaysResponseDto.self, from: Data(legacyJson.utf8))
        XCTAssertEqual(legacyDecoded.virtualDisplayDriverInfo?.id, "idd-legacy")
    }

    private static let sampleHttp201Av1Hdr10Json = """
    {
      "ok": true,
      "stream": {
        "streamId": 77,
        "transport": "dish_udp",
        "ownerRole": "guest",
        "displaySourceId": "disp-0",
        "hasVideo": true,
        "hasAudio": true,
        "audioRoute": "both",
        "audioSource": "app_process",
        "soundStrategy": "virtual_sink",
        "audioChannels": 6,
        "video": {
          "codec": "av1",
          "width": 2560,
          "height": 1440,
          "fps": 120,
          "hdr": "hdr10",
          "bitDepth": 10
        }
      },
      "port": 9880,
      "salt": "00112233445566778899aabbccddeeff",
      "viewerTag": "0123456789abcdef",
      "aead": "chacha20poly1305",
      "audioChannels": 6,
      "capturedChannels": 6,
      "fastPath": 3
    }
    """

    func testHttp201RealSatelliteNestedStreamVideoAv1Hdr10AndAudioRouteDecodeCleanly() throws {
        var action = try JSONDecoder().decode(MultiStreamActionResponseDto.self, from: Data(Self.sampleHttp201Av1Hdr10Json.utf8))
        action.httpStatus = 201
        XCTAssertTrue(action.isSuccess)
        XCTAssertEqual(action.streamEntry?.audioRoute, .both)
        XCTAssertEqual(action.streamEntry?.audioSource, .appProcess)
        let dto = try XCTUnwrap(action.toScreenStreamDto())
        XCTAssertEqual(dto.id, 77)
        XCTAssertEqual(dto.port, 9880)
        XCTAssertEqual(dto.viewerTag, "0123456789abcdef")
        XCTAssertEqual(dto.video?.codec, "av1")
        XCTAssertEqual(dto.video?.isHdr10, true)
        XCTAssertEqual(dto.audio?.channels, 6)
        XCTAssertEqual(dto.audio?.capturedChannels, 6)
        XCTAssertEqual(dto.audio?.soundStrategy, "virtual_sink")
    }

    func testBare403DoesNotRevokeGrantAndFastPathFalseDecodesZero() throws {
        var forbidden = MultiStreamActionResponseDto()
        forbidden.httpStatus = 403
        forbidden.error = "takeover requires admin"
        forbidden.code = "FORBIDDEN"
        XCTAssertFalse(forbidden.screenNotGranted)
        forbidden.code = ProtocolConstants.authCodeScreenNotGranted
        XCTAssertTrue(forbidden.screenNotGranted)

        var stateForbidden = ScreenStateResponse()
        stateForbidden.httpStatus = 403
        stateForbidden.code = "FORBIDDEN"
        XCTAssertFalse(stateForbidden.screenNotGranted)
        stateForbidden.code = ProtocolConstants.authCodeScreenNotGranted
        XCTAssertTrue(stateForbidden.screenNotGranted)

        let fastPathFalse = try JSONDecoder().decode(
            MultiStreamActionResponseDto.self,
            from: Data(#"{"ok":true,"fastPath":false}"#.utf8)
        )
        XCTAssertEqual(fastPathFalse.fastPath, 0)

        let castShort = try JSONDecoder().decode(
            StreamRosterEntryDto.self,
            from: Data(#"{"streamId":1,"transport":"cast","displaySourceId":"d0"}"#.utf8)
        )
        let castWebRtc = try JSONDecoder().decode(
            StreamRosterEntryDto.self,
            from: Data(#"{"streamId":2,"transport":"cast_webrtc","displaySourceId":"d0"}"#.utf8)
        )
        XCTAssertTrue(castShort.isCast)
        XCTAssertTrue(castWebRtc.isCast)
    }

    func testScreenAudioPlayerDownmixes71To51AndRecoversFromPausedProducerWithoutSilence() {
        let player = ScreenAudioPlayer(onSystemAudioStop: {})
        player.configureChannelsForTesting(inputChannels: 8, outputChannels: 6)
        let src: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.1, 0.1]
        let written = src.withUnsafeBufferPointer { ptr in
            ptr.baseAddress.map { player.writeInterleavedFloat32($0, frameCount: 1, inputChannels: 8) } ?? 0
        }
        XCTAssertEqual(written, 1)
        XCTAssertEqual(player.healthSnapshot().hardwareOutputChannels, 6)
        XCTAssertEqual(player.healthSnapshot().bufferedFrames, 1)

        // B3 regression: pausing producer + reconciling with UNCHANGED channels must reopen producer!
        player.pauseProducerNonBlocking()
        XCTAssertTrue(player.isProducerPaused)
        var decoder: Opus5msDecoder? = Opus5msDecoder(channels: 8)
        let result = MediaReceiveRunner.reconcileAudioToggle(
            audioEnabled: true,
            targetChannels: 8,
            currentChannels: 8,
            decoder: &decoder,
            audioPlayer: player,
            enableAudioHardware: false
        )
        XCTAssertTrue(result.audioEnabled)
        XCTAssertEqual(result.audioChannels, 8)
        // Drain control queue before verifying producer reopened cleanly.
        let syncOk = player.start(channels: 8, enableHardwareOutput: false)
        XCTAssertTrue(syncOk)
        XCTAssertFalse(player.isProducerPaused)

        // P2-B1: disabling audio (e.g. pc_only / off) must pause & stop the running audio player cleanly.
        let disabled = MediaReceiveRunner.reconcileAudioToggle(
            audioEnabled: false,
            targetChannels: 8,
            currentChannels: 8,
            decoder: &decoder,
            audioPlayer: player,
            enableAudioHardware: false
        )
        XCTAssertFalse(disabled.audioEnabled)
        XCTAssertFalse(player.isRunning)
        XCTAssertTrue(player.isProducerPaused)
        player.stop()
    }

    @MainActor
    func testPadFeedSuppressesGamepadMotionTouchpadDuringUiAndStripsOverlayChord() {
        let processor = GamepadInputProcessor(untunedZones: GamepadInputProcessor.Deadzones())
        let recorder = InputRecorder()
        processor.route(recorder.route)
        let feed = processor.feed(for: "pad-1")

        let overlayCount = AtomicCounter()
        let modeCount = AtomicCounter()
        feed.setPlayChordCallbacks(PlayChordCallbacks(
            onOverlayChord: { overlayCount.increment() },
            onModeToggleChord: { modeCount.increment() }
        ))
        feed.setOwnershipMode(.playGameWithChords)

        let chord = GamepadReport(buttons: OverlayChordDetector.chordMask | WireButton.faceA.bit)
        feed.publish(chord, nowNs: 1_000_000)
        XCTAssertEqual(overlayCount.current(), 1)
        XCTAssertEqual(recorder.reports.last?.report.buttons, WireButton.faceA.bit)
        feed.publish(.released, nowNs: 2_000_000)

        feed.setOwnershipMode(.suppressedForUi)
        let countBefore = recorder.reports.count
        let stampsBefore = recorder.stamps.count
        feed.publish(GamepadReport(buttons: WireButton.faceB.bit), nowNs: 3_000_000)
        feed.publishMotion(MotionSample(gyroX: 10, gyroY: 0, gyroZ: 0, accelX: 0, accelY: 0, accelZ: 0), nowNs: 50_000_000)
        feed.publishTouchpad(TouchpadSample(finger0: .none, finger1: .none, buttonPressed: true), nowNs: 60_000_000)
        XCTAssertEqual(recorder.reports.count, countBefore, "UI ownership must suppress wire gamepad reports")
        XCTAssertEqual(recorder.stamps.count, stampsBefore, "UI ownership must suppress motion and touchpad samples")
    }

    @MainActor
    func testGameControllerSnapshotWithMicroGamepadIsNeverFilteredAsSystemRemote() {
        let snapshot = GCController.withMicroGamepad()
        XCTAssertFalse(
            GameControllerInput.isSystemRemote(snapshot),
            "Synthetic XCTest snapshots must never be misclassified as physical Siri Remotes"
        )
    }

    @MainActor
    func testSetPictureOverlayPausedNeverFabricatesVisibilityWhenHidden() {
        let suite = "dish.tests.round3.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil))
        let wifi = WifiConnectionManager(store: store, deviceName: { "iPhone" })
        let manager = ScreenSessionManager(wifi: wifi)
        manager.enableAudioHardware = false
        XCTAssertFalse(manager.pictureOverlayVisible)
        manager.setPictureOverlayPaused(true)
        XCTAssertFalse(manager.pictureOverlayVisible, "NAV-IOS-5 / NAV-TVOS-4: pausing auto-hide must not summon overlay")
        manager.setPictureOverlayPaused(false)
        XCTAssertFalse(manager.pictureOverlayVisible)
    }

    @MainActor
    func testDesktopVirtualMouseDriverIsZeroHzWhenPadsAreNeutral() {
        let processor = GamepadInputProcessor(untunedZones: GamepadInputProcessor.Deadzones())
        _ = processor.feed(for: "pad-idle")
        let driver = DesktopVirtualMouseDriver(processor: processor)
        driver.start()
        XCTAssertTrue(driver.isRunning)
        XCTAssertFalse(driver.isTickLoopActive, "N3: neutral sticks must keep 0 Hz idle without spawning a tick task")
        driver.stop()
        XCTAssertFalse(driver.isRunning)
    }
}
