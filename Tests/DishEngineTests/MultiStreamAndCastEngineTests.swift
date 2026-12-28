// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest
@testable import DishEngine

final class MultiStreamAndCastEngineTests: XCTestCase {

    private static let protocol8ScreenStateJSON = """
    {
      "epoch": 12,
      "multiStream": {
        "enabled": true,
        "maxConcurrentStreams": 4,
        "maxVirtualDisplays": 2,
        "isAdmin": true,
        "panicMuted": false
      },
      "capacity": {
        "activeStreams": 2,
        "maxStreams": 4,
        "activeVirtualDisplays": 1,
        "maxVirtualDisplays": 2
      },
      "displays": [
        {
          "id": "disp-0", "name": "Primary Monitor", "kind": "physical",
          "width": 2560, "height": 1440, "refreshHz": 144, "primary": true
        },
        {"id": "disp-v1", "name": "Virtual 1", "kind": "virtual", "width": 1920, "height": 1080, "refreshHz": 60}
      ],
      "roster": [
        {
          "streamId": "st-1", "deviceId": "dev-a", "deviceName": "Living Room TV",
          "displayId": "disp-0", "inputPolicy": "interactive", "isSelf": true
        },
        {
          "streamId": "st-2", "deviceId": "dev-b", "deviceName": "Guest iPad",
          "displayId": "disp-v1", "inputPolicy": "gamepad_only", "pendingApproval": false
        }
      ],
      "stream": {
        "id": 99,
        "port": 9880,
        "audio": {
          "codec": "opus",
          "channels": 6,
          "bitrateKbps": 256,
          "soundStrategy": "virtual_sink",
          "soundStrategyLocked": true,
          "hostSoundPeriodMs": 5.0
        }
      }
    }
    """

    func testProtocol8ScreenStateDecodesMultiStreamCapacityDisplaysRosterAndSoundStrategy() throws {
        let decoded = try JSONDecoder().decode(ScreenStateResponse.self, from: Data(Self.protocol8ScreenStateJSON.utf8))
        XCTAssertEqual(decoded.multiStream?.enabled, true)
        XCTAssertEqual(decoded.multiStream?.isAdmin, true)
        XCTAssertEqual(decoded.capacity?.canCreateVirtualDisplay, true)
        XCTAssertEqual(decoded.displays.count, 2)
        XCTAssertTrue(decoded.displays[1].isVirtual)
        XCTAssertEqual(decoded.roster.count, 2)
        XCTAssertEqual(decoded.roster[0].inputPolicy, .interactive)
        XCTAssertEqual(decoded.roster[1].inputPolicy, .gamepadOnly)
        XCTAssertEqual(decoded.stream?.audio?.bitrateKbps, 256)
        XCTAssertEqual(decoded.stream?.audio?.soundStrategy, "virtual_sink")
        XCTAssertEqual(decoded.stream?.audio?.soundStrategyLocked, true)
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
              "nativeDish": {"deviceId": "dev-tv", "name": "Living Room TV", "platform": "androidtv"}
            }
          ]
        }
        """
        let targets = try JSONDecoder().decode(ScreenTargetsResponse.self, from: Data(targetsJson.utf8))
        XCTAssertTrue(targets.castBlocked)
        XCTAssertEqual(targets.targets.first?.capabilityTier, "android-tv")
        XCTAssertEqual(targets.targets.first?.nativeDish?.deviceId, "dev-tv")

        XCTAssertEqual(StreamAudioRouteV8(fromLegacyAudio: "picture"), .withStream)
        XCTAssertEqual(StreamAudioRouteV8(fromLegacyAudio: "self"), .deviceOnly)
        XCTAssertEqual(StreamAudioRouteV8(fromLegacyAudio: "none"), .off)

        let overlayData = try JSONEncoder().encode(CastOverlayRequestDto(mode: .pinned))
        let overlayObj = try XCTUnwrap(JSONSerialization.jsonObject(with: overlayData) as? [String: Any])
        XCTAssertEqual(overlayObj["overlay"] as? String, "pinned")
    }
}
