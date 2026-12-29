// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest
@testable import DishEngine

final class MultiStreamAndCastEngineTests: XCTestCase {

    /// Matches live `satellite/src/net/screen_json.cpp` (`GET /api/screen` v8).
    private static let liveSatelliteV8ScreenJSON = """
    {
      "epoch": 12,
      "protocolVersion": 8,
      "stream": {
        "id": 101,
        "port": 9880,
        "audio": {
          "codec": "opus",
          "channels": 6,
          "bitrateKbps": 256,
          "soundStrategy": "virtual_sink",
          "soundStrategyLocked": true,
          "hostSoundPeriodMs": 5.0
        }
      },
      "multiStream": {
        "maxStreams": 4,
        "maxCastLanes": 4,
        "maxVirtualDisplays": 2,
        "activeVirtualDisplays": 1,
        "panicMutedGuests": true,
        "streams": [
          {
            "streamId": 101,
            "transport": "dish_udp",
            "ownerRole": "admin",
            "deviceId": "dev-a",
            "deviceName": "Living Room TV",
            "displaySourceId": "disp-0",
            "displayKind": "physical",
            "inputPolicy": "interactive"
          },
          {
            "streamId": 102,
            "transport": "cast_webrtc",
            "ownerRole": "guest",
            "deviceId": "dev-b",
            "deviceName": "Guest iPad",
            "displaySourceId": "disp-v1",
            "displayKind": "virtual",
            "inputPolicy": "gamepad_only"
          }
        ],
        "displays": [
          {
            "id": "disp-0", "label": "Display 1", "friendlyName": "Primary Monitor",
            "kind": "physical", "width": 2560, "height": 1440, "refreshHz": 144, "primary": true
          },
          {
            "id": "disp-v1", "label": "Virtual 1",
            "kind": "virtual", "width": 1920, "height": 1080, "refreshHz": 60
          }
        ]
      }
    }
    """

    func testLiveSatelliteProtocol8ScreenStateDecodesNestedMultiStreamAndDerivesAdminSelf() throws {
        let decoded = try JSONDecoder().decode(ScreenStateResponse.self, from: Data(Self.liveSatelliteV8ScreenJSON.utf8))
        XCTAssertEqual(decoded.multiStream?.enabled, true)
        XCTAssertEqual(decoded.multiStream?.isAdmin, true)
        XCTAssertEqual(decoded.multiStream?.panicMuted, true)
        XCTAssertEqual(decoded.myStreamId, "101")
        XCTAssertEqual(decoded.capacity?.maxStreams, 4)
        XCTAssertEqual(decoded.capacity?.activeVirtualDisplays, 1)
        XCTAssertEqual(decoded.capacity?.canCreateVirtualDisplay, true)
        XCTAssertEqual(decoded.displays.count, 2)
        XCTAssertEqual(decoded.displays[0].name, "Primary Monitor")
        XCTAssertEqual(decoded.displays[1].name, "Virtual 1")
        XCTAssertTrue(decoded.displays[1].isVirtual)
        XCTAssertEqual(decoded.roster.count, 2)
        XCTAssertEqual(decoded.roster[0].streamId, "101")
        XCTAssertEqual(decoded.roster[0].displayId, "disp-0")
        XCTAssertTrue(decoded.roster[0].isSelf)
        XCTAssertFalse(decoded.roster[0].isCast)
        XCTAssertEqual(decoded.roster[1].streamId, "102")
        XCTAssertEqual(decoded.roster[1].inputPolicy, .gamepadOnly)
        XCTAssertTrue(decoded.roster[1].isCast)
        XCTAssertEqual(decoded.stream?.audio?.bitrateKbps, 256)
        XCTAssertEqual(decoded.stream?.audio?.soundStrategy, "virtual_sink")
        XCTAssertEqual(decoded.stream?.audio?.soundStrategyLocked, true)
    }

    func testProtocol8NestedCreatePatchRequestAndCompactActionRepliesMatchLiveSatellite() throws {
        let createReq = CreateStreamRequestDto(
            app: "hades2",
            displaySource: CreateStreamRequestDto.DisplaySourceBody(mode: "create_virtual"),
            audio: CreateStreamRequestDto.AudioBody(route: StreamAudioRouteV8.withStream.rawValue)
        )
        let createData = try JSONEncoder().encode(createReq)
        let createObj = try XCTUnwrap(JSONSerialization.jsonObject(with: createData) as? [String: Any])
        let displaySrc = try XCTUnwrap(createObj["displaySource"] as? [String: Any])
        let audioObj = try XCTUnwrap(createObj["audio"] as? [String: Any])
        XCTAssertEqual(displaySrc["mode"] as? String, "create_virtual")
        XCTAssertEqual(audioObj["route"] as? String, "with_stream")

        let patchReq = PatchStreamRequestDto(displayId: "disp-v1")
        let patchData = try JSONEncoder().encode(patchReq)
        let patchObj = try XCTUnwrap(JSONSerialization.jsonObject(with: patchData) as? [String: Any])
        let patchSrc = try XCTUnwrap(patchObj["displaySource"] as? [String: Any])
        XCTAssertEqual(patchSrc["mode"] as? String, "attach")
        XCTAssertEqual(patchSrc["displayId"] as? String, "disp-v1")

        let compact201 = Data(#"{"ok":true,"stream":{"streamId":105,"ownerRole":"admin"},"port":9880}"#.utf8)
        var actionReply = try JSONDecoder().decode(MultiStreamActionResponseDto.self, from: compact201)
        actionReply.httpStatus = 201
        XCTAssertTrue(actionReply.isSuccess)
        XCTAssertEqual(actionReply.streamId, "105")

        let hostJson = Data(#"{"hostName":"Studio PC","macAddresses":["AA:BB:CC:DD:EE:FF"],"canSleep":true}"#.utf8)
        let host = try JSONDecoder().decode(HostInfoDto.self, from: hostJson)
        XCTAssertEqual(host.hostname, "Studio PC")
        XCTAssertEqual(host.primaryMacAddress, "AA:BB:CC:DD:EE:FF")
    }

    func testCastTargetsAndOverlayRequestDtoMatchWireContract() throws {
        let targetsJson = """
        {
          "searching": false,
          "castBlocked": true,
          "targets": [
            {
              "id": "cast:tv1",
              "name": "Living Room TV",
              "model": "Chromecast with Google TV",
              "kind": "cast",
              "capabilityTier": "android-tv",
              "nativeDish": {"deviceId": "dev-tv", "name": "Living Room TV", "platform": "androidtv", "online": true}
            }
          ]
        }
        """
        let targets = try JSONDecoder().decode(ScreenTargetsResponse.self, from: Data(targetsJson.utf8))
        XCTAssertTrue(targets.castBlocked)
        XCTAssertEqual(targets.targets.first?.capabilityTier, "android-tv")
        XCTAssertEqual(targets.targets.first?.nativeDish?.deviceId, "dev-tv")
        XCTAssertEqual(targets.targets.first?.nativeDish?.online, true)

        XCTAssertEqual(StreamAudioRouteV8(fromLegacyAudio: "picture"), .withStream)
        XCTAssertEqual(StreamAudioRouteV8(fromLegacyAudio: "self"), .deviceOnly)
        XCTAssertEqual(StreamAudioRouteV8(fromLegacyAudio: "none"), .off)

        let overlayData = try JSONEncoder().encode(CastOverlayRequestDto(mode: .pinned))
        let overlayObj = try XCTUnwrap(JSONSerialization.jsonObject(with: overlayData) as? [String: Any])
        XCTAssertEqual(overlayObj["overlay"] as? String, "pinned")
    }
}
