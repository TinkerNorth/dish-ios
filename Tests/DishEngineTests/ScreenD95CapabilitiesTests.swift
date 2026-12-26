// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Tests D-95 additive `capabilities.host.{screen,sound}` decoding,
/// `/api/screen` `stream.{video,audio,telemetry}` decoding, backward
/// compatibility with pre-D-95 Protocol 6 Satellites, and EDR HDR10 offers.
final class ScreenD95CapabilitiesTests: XCTestCase {

    func testD95HostScreenAndSoundCapabilitiesDecode() throws {
        let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(Self.fullCapabilitiesJSON.utf8))
        XCTAssertTrue(probe.host.screenPresent)
        XCTAssertTrue(probe.host.screen.hasStrategyMetadata)
        XCTAssertEqual(probe.host.screen.strategyConfigured, "auto")
        XCTAssertEqual(probe.host.screen.strategyActive, "virtual_driver_encode")
        XCTAssertEqual(probe.host.screen.strategies.count, 3)
        XCTAssertEqual(probe.host.screen.virtualDisplayDriver?.id, "satellite")
        XCTAssertEqual(probe.host.screen.virtualDisplayDriver?.installed, true)
        XCTAssertEqual(probe.host.screen.virtualDisplayDriver?.inDriverEncode, true)
        XCTAssertEqual(probe.host.screen.virtualDisplayDriver?.maxRefreshHz, 1000)
        XCTAssertEqual(probe.host.screen.hdrMode, "auto")
        XCTAssertTrue(probe.host.screen.hdr10Supported)
        XCTAssertEqual(probe.host.screen.matchClientMode, true)
        XCTAssertEqual(probe.host.screen.refreshMultiplier, "2x")
        XCTAssertTrue(probe.host.screen.blankPhysicalSupported)
        XCTAssertFalse(probe.host.screen.blankPhysicalEnabled)
        XCTAssertEqual(probe.host.screen.encoderName, "NVIDIA GeForce RTX 4090 (NVENC)")
        XCTAssertFalse(probe.host.screen.softwareEncoder)
        XCTAssertEqual(probe.host.screen.displays.first?.label, "Display 1")
        XCTAssertEqual(probe.host.sound.strategyActive, "virtual_sink")
        XCTAssertEqual(probe.host.sound.periodMs, 5.0)
    }

    func testLegacyProtocolSixCapabilitiesOmitD95StrategyMetadata() throws {
        let legacyJson = """
        {"protocolVersion":6,
         "host":{"screen":{"supported":true,"available":true},
                 "sound":{"supported":true,"available":true}}}
        """
        let legacy = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(legacyJson.utf8))
        XCTAssertTrue(legacy.host.screen.supported)
        XCTAssertFalse(legacy.host.screen.hasStrategyMetadata)
        XCTAssertNil(legacy.host.screen.strategyActive)
        XCTAssertFalse(legacy.host.screen.softwareEncoder)
        XCTAssertNil(legacy.host.sound.strategyActive)
    }

    func testD95ScreenStreamVideoAudioAndTelemetryDecode() throws {
        let state = try JSONDecoder().decode(ScreenStateResponse.self, from: Data(Self.fullScreenStateJSON.utf8))
        let stream = try XCTUnwrap(state.stream)
        XCTAssertEqual(stream.video?.isHdr10, true)
        XCTAssertEqual(stream.video?.bitDepth, 10)
        XCTAssertEqual(stream.video?.colorSpace, "bt2020pq")
        XCTAssertEqual(stream.video?.displayMode, "virtual_driver_encode")
        XCTAssertEqual(stream.video?.virtualRefreshHz, 240)
        XCTAssertEqual(stream.video?.cursorChannel, true)
        XCTAssertEqual(stream.audio?.soundStrategy, "virtual_sink")
        XCTAssertEqual(stream.telemetry?.captureUs, 620)
        XCTAssertEqual(stream.telemetry?.encodeUs, 1150)
        XCTAssertEqual(stream.telemetry?.hostQueueUs, 180)
        XCTAssertEqual(stream.telemetry?.softwareEncoder, false)
    }

    func testViewerDescriptionAdvertisesHdr10OnlyOnEdrHevcDevices() {
        let salt = Data(repeating: 0xAA, count: 16)
        let edrOffer = ScreenHardwareCaps.viewerDescription(
            port: 50000,
            viewerSalt: salt,
            display: ScreenDisplayMetrics(widthPx: 2796, heightPx: 1290, maxFps: 120, maxEdrHeadroom: 8.0),
            hevcHardwareDecode: true
        )
        XCTAssertEqual(edrOffer.video.first { $0.codec == "hevc" }?.hdr10, true)
        XCTAssertEqual(edrOffer.video.first { $0.codec == "h264" }?.hdr10, false)
        XCTAssertTrue(edrOffer.display.hdr10)
        XCTAssertEqual(edrOffer.display.maxLuminanceNits, 800)

        let sdrOffer = ScreenHardwareCaps.viewerDescription(
            port: 50000,
            viewerSalt: salt,
            display: ScreenDisplayMetrics(widthPx: 1920, heightPx: 1080, maxFps: 60, maxEdrHeadroom: 1.0),
            hevcHardwareDecode: true
        )
        XCTAssertTrue(sdrOffer.video.allSatisfy { !$0.hdr10 })
        XCTAssertFalse(sdrOffer.display.hdr10)
        XCTAssertNil(sdrOffer.display.maxLuminanceNits)

        let noHevcOffer = ScreenHardwareCaps.viewerDescription(
            port: 50000,
            viewerSalt: salt,
            display: ScreenDisplayMetrics(widthPx: 2796, heightPx: 1290, maxFps: 120, maxEdrHeadroom: 8.0),
            hevcHardwareDecode: false
        )
        XCTAssertEqual(noHevcOffer.video.map(\.codec), ["h264"])
        XCTAssertFalse(noHevcOffer.video[0].hdr10)
        XCTAssertFalse(noHevcOffer.display.hdr10)
    }

    private static let fullCapabilitiesJSON = """
    {
      "protocolVersion": 6,
      "serverVersion": "2.7.0",
      "host": {
        "screen": {
          "supported": true,
          "available": true,
          "strategyConfigured": "auto",
          "strategyActive": "virtual_driver_encode",
          "strategies": [
            {"id": "auto", "supported": true, "available": true, "reason": null},
            {"id": "virtual_driver_encode", "supported": true, "available": true, "reason": null},
            {"id": "physical_mirror", "supported": true, "available": true, "reason": null}
          ],
          "virtualDisplayDriver": {
            "id": "satellite",
            "installed": true,
            "version": "1.0.0.100",
            "bundledVersion": "1.0.0.100",
            "versionState": "current",
            "inDriverEncode": true,
            "maxRefreshHz": 1000
          },
          "hdrMode": "auto",
          "hdr10Supported": true,
          "matchClientMode": true,
          "refreshMultiplier": "2x",
          "blankPhysicalSupported": true,
          "blankPhysicalEnabled": false,
          "encoderName": "NVIDIA GeForce RTX 4090 (NVENC)",
          "softwareEncoder": false,
          "displays": [
            {"id": "disp:1", "label": "Display 1", "width": 2560, "height": 1440,
             "refreshHz": 144, "hdr10": true, "primary": true, "virtual": false}
          ]
        },
        "sound": {
          "supported": true,
          "available": true,
          "strategyConfigured": "auto",
          "strategyActive": "virtual_sink",
          "strategies": [{"id": "virtual_sink", "supported": true, "available": true, "reason": null}],
          "periodMs": 5.0
        }
      }
    }
    """

    private static let fullScreenStateJSON = """
    {
      "epoch": 41,
      "apps": [],
      "video": {"on": "self"},
      "audio": {"on": "self", "route": "picture"},
      "stream": {
        "id": 99,
        "port": 9880,
        "salt": "00112233445566778899aabbccddeeff",
        "viewerTag": "0123456789abcdef",
        "aead": "aes256gcm",
        "video": {
          "codec": "hevc",
          "width": 2560,
          "height": 1440,
          "fps": 120,
          "hdr": "hdr10",
          "bitDepth": 10,
          "colorSpace": "bt2020pq",
          "displayMode": "virtual_driver_encode",
          "virtualRefreshHz": 240,
          "cursorChannel": true
        },
        "audio": {
          "codec": "opus",
          "channels": 2,
          "sampleRate": 48000,
          "frameUs": 5000,
          "soundStrategy": "virtual_sink"
        },
        "telemetry": {
          "captureUs": 620,
          "encodeUs": 1150,
          "hostQueueUs": 180,
          "networkRttUs": 480,
          "clientDecodeUs": 1820,
          "clientPipelineUs": 2400,
          "fps": 120,
          "bitrateBps": 42500000,
          "targetBitrateBps": 45000000,
          "lossPerMillion": 0,
          "codec": "hevc",
          "hdr": "hdr10",
          "displayMode": "virtual_driver_encode",
          "strategyActive": "virtual_driver_encode",
          "soundStrategyActive": "virtual_sink",
          "encoderName": "RTX 4090 (NVENC)",
          "softwareEncoder": false
        }
      }
    }
    """
}
