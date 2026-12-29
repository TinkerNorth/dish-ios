// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController
import XCTest
@testable import DishEngine

/// Round-3 engine parity tests covering Path B 403/429 classification, Protocol v8
/// REST models (`MS-IOS-01/02/04/08`), surround downmix (`APP-EDGE-08/09`),
/// `PadFeed` zero-leak chords & suppression (`LH-XPLAT-10`), `GameControllerInput`
/// `isSnapshot` Siri Remote guard (`APP-EDGE-03`), and `PlayOverlayStack` hold safety.
final class Round3EngineParityTests: XCTestCase {

    func testPairingClientClassifiesPathB403WindowClosedAnd429RateLimited() {
        let closed403 = PairResponse(httpStatus: 403, ok: false, error: "pairingWindowClosed", reachable: true)
        XCTAssertEqual(PairingClient.classify(closed403), .pairingWindowClosed)

        let closedByError = PairResponse(httpStatus: 200, ok: false, error: "pairingWindowClosed", reachable: true)
        XCTAssertEqual(PairingClient.classify(closedByError), .pairingWindowClosed)

        let rate429 = PairResponse(httpStatus: 429, ok: false, error: "rateLimited", retryAfterSec: 12, reachable: true)
        XCTAssertEqual(PairingClient.classify(rate429), .rateLimited(retryAfterSec: 12))

        let pinBurned = PairResponse(httpStatus: 429, ok: false, error: "pinBurned", pinBurned: true, retryAfterSec: 30, reachable: true)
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

    func testHttp201MediaOfferBuildsImmediateStreamDtoAndBare403DoesNotRevokeGrant() throws {
        let offerJson = """
        {
          "ok": true,
          "stream": { "streamId": 77, "transport": "dish_udp", "ownerRole": "guest", "displaySourceId": "disp-0" },
          "port": 9880,
          "salt": "00112233445566778899aabbccddeeff",
          "viewerTag": "0123456789abcdef",
          "aead": "chacha20poly1305",
          "audioChannels": 6,
          "capturedChannels": 6,
          "fastPath": 3
        }
        """
        var action = try JSONDecoder().decode(MultiStreamActionResponseDto.self, from: Data(offerJson.utf8))
        action.httpStatus = 201
        XCTAssertTrue(action.isSuccess)
        let dto = try XCTUnwrap(action.toScreenStreamDto())
        XCTAssertEqual(dto.id, 77)
        XCTAssertEqual(dto.port, 9880)
        XCTAssertEqual(dto.viewerTagHex, "0123456789abcdef")
        XCTAssertEqual(dto.audio?.channels, 6)
        XCTAssertEqual(dto.audio?.capturedChannels, 6)

        // MS-IOS-04: Policy 403 FORBIDDEN must NOT revoke screen grant; only SCREEN_NOT_GRANTED does.
        var forbidden = MultiStreamActionResponseDto(httpStatus: 403, error: "takeover requires admin", code: "FORBIDDEN")
        XCTAssertFalse(forbidden.screenNotGranted)
        forbidden.code = ProtocolConstants.authCodeScreenNotGranted
        XCTAssertTrue(forbidden.screenNotGranted)

        var stateForbidden = ScreenStateResponse()
        stateForbidden.httpStatus = 403
        stateForbidden.code = "FORBIDDEN"
        XCTAssertFalse(stateForbidden.screenNotGranted)
        stateForbidden.code = ProtocolConstants.authCodeScreenNotGranted
        XCTAssertTrue(stateForbidden.screenNotGranted)

        // MS-IOS-08: Both "cast" and "cast_webrtc" resolve isCast == true.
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

    func testScreenAudioPlayerDownmixes71To51AndSupportsNonBlockingProducerPause() {
        let player = ScreenAudioPlayer(onSystemAudioStop: {})
        player.configureChannelsForTesting(inputChannels: 8, outputChannels: 6)
        let src: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.1, 0.1]
        let written = src.withUnsafeBufferPointer { ptr in
            ptr.baseAddress.map { player.enqueueInterleavedFloat32($0, frameCount: 1, inputChannels: 8) } ?? 0
        }
        XCTAssertEqual(written, 1)
        XCTAssertEqual(player.healthSnapshot().hardwareOutputChannels, 6)
        XCTAssertEqual(player.healthSnapshot().bufferedFrames, 1)

        // Non-blocking producer pause rejects subsequent writes without locking.
        player.pauseProducerNonBlocking()
        let blocked = src.withUnsafeBufferPointer { ptr in
            ptr.baseAddress.map { player.enqueueInterleavedFloat32($0, frameCount: 1, inputChannels: 8) } ?? 0
        }
        XCTAssertEqual(blocked, 0)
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

        // Overlay chord LB + RB + Select + Start fires once with 0 chord bits leaked on wire.
        let chord = GamepadReport(buttons: OverlayChordDetector.chordMask | WireButton.faceA.bit)
        feed.publish(chord, nowNs: 1_000_000)
        XCTAssertEqual(overlayCount.current(), 1)
        XCTAssertEqual(recorder.reports.last?.report.buttons, WireButton.faceA.bit)
        feed.publish(.released, nowNs: 2_000_000)

        // Suppressed-for-UI mode blocks reports, motion, and hardware touchpad completely.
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
        let manager = ScreenSessionManager(wifi: WifiConnectionManager(), enableAudioHardware: false)
        XCTAssertFalse(manager.pictureOverlayVisible)
        manager.setPictureOverlayPaused(true)
        XCTAssertFalse(manager.pictureOverlayVisible, "NAV-IOS-5 / NAV-TVOS-4: pausing auto-hide must not summon overlay")
        manager.setPictureOverlayPaused(false)
        XCTAssertFalse(manager.pictureOverlayVisible)
    }
}
