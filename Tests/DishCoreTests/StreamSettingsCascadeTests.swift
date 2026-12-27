// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

/// D-103 pure domain tests covering the 3-tier + live session cascade,
/// compact sparse JSON encoding, legacy migration, fast-path classification,
/// Satellite wire DTO (`maxBitrateKbps: 0`), and high-refresh Moonlight resolution.
final class StreamSettingsCascadeTests: XCTestCase {

    func testFourTierCascadeResolvesGlobalPerPcPerGameAndLiveSession() {
        let global = StreamQuickSettings(
            resolution: .p1440,
            frameRate: .fps120,
            bitrate: .mbps50,
            pacingMode: .balanced,
            codec: .hevc,
            color: .yuv420,
            hdr: .auto,
            audio: .stereo,
            displayStrategy: .virtual,
            sessionMode: .game
        )
        var perPc = SparseStreamSettings.empty
        perPc.codec = .av1
        perPc.audio = .surround51

        var perGame = SparseStreamSettings.empty
        perGame.resolution = .p4k
        perGame.hdr = .on

        var live = SparseStreamSettings.empty
        live.bitrate = .mbps120
        live.hdr = .off

        let resolved = StreamSettingsCascade.resolve(
            global: global,
            perPc: perPc,
            perGame: perGame,
            liveSession: live
        )
        XCTAssertEqual(resolved.resolution, .p4k)
        XCTAssertEqual(resolved.frameRate, .fps120)
        XCTAssertEqual(resolved.hdr, .off)
        XCTAssertEqual(resolved.bitrate, .mbps120)
        XCTAssertEqual(resolved.pacingMode, .balanced)
        XCTAssertEqual(resolved.codec, .av1)
        XCTAssertEqual(resolved.audio, .surround51)
        XCTAssertEqual(resolved.displayStrategy, .virtual)
        XCTAssertEqual(resolved.sessionMode, .game)
    }

    func testSparseSettingsCompactEncodingOmitsUnsetFieldsAndMigratesLegacyPayload() throws {
        var sparse = SparseStreamSettings.empty
        sparse.hdr = .on
        let encoded = try JSONEncoder().encode(sparse)
        let jsonText = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertTrue(jsonText.contains("\"hdr\":\"on\""))
        XCTAssertFalse(jsonText.contains("resolution"), "Unset sparse knobs must be omitted for tvOS storage budget")
        XCTAssertFalse(jsonText.contains("bitrate"), "Unset sparse knobs must be omitted")

        // Legacy flat StreamQuickSettings JSON with virtualDisplay: true migrates cleanly.
        let legacyJSON = """
        {"resolution":"p1440","frameRate":"auto","bitrate":"auto","codec":"auto","hdr":"auto","audio":"auto","virtualDisplay":true}
        """
        let migrated = try JSONDecoder().decode(SparseStreamSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(migrated.resolution, .p1440)
        XCTAssertEqual(migrated.displayStrategy, .virtual)
        XCTAssertNil(migrated.codec, "Legacy auto fields must not become explicit overrides")
    }

    func testSatelliteWireDtoEncodesExactKeysAndZeroBitrateForAutoReset() throws {
        let settings = StreamQuickSettings(
            resolution: .p4k,
            frameRate: .fps144,
            bitrate: .auto,
            pacingMode: .smooth,
            codec: .pyrowave,
            color: .yuv444,
            hdr: .on,
            audio: .surround71,
            displayStrategy: .physical,
            sessionMode: .desktop
        )
        let wire = ScreenQuickSettingsWireDto(
            resolved: settings,
            displayWidth: 3840,
            displayHeight: 2160,
            includeZeroBitrateForAuto: true
        )
        let data = try JSONEncoder().encode(wire)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["maxWidth"] as? Int, 3840)
        XCTAssertEqual(obj["maxHeight"] as? Int, 2160)
        XCTAssertEqual(obj["maxFps"] as? Int, 144)
        XCTAssertEqual(obj["maxBitrateKbps"] as? Int, 0)
        XCTAssertEqual(obj["hdr"] as? String, "hdr10")
        XCTAssertEqual(obj["codec"] as? String, "pyrowave")
        XCTAssertEqual(obj["chroma"] as? String, "444")
        XCTAssertEqual(obj["audioChannels"] as? Int, 8)
        XCTAssertEqual(obj["pacingMode"] as? String, "smooth")
        XCTAssertEqual(obj["displayStrategy"] as? String, "physical")
        XCTAssertEqual(obj["sessionMode"] as? String, "desktop")
    }

    func testReconfigureFastPathClassifiesSatelliteAndMoonlightCorrectly() {
        let base = StreamQuickSettings.defaults
        var bitrateChanged = base
        bitrateChanged.bitrate = .mbps80
        XCTAssertEqual(
            StreamReconfigureFastPath.classify(from: base, to: bitrateChanged, isSatellite: true),
            .fastPath1
        )
        XCTAssertEqual(
            StreamReconfigureFastPath.classify(from: base, to: bitrateChanged, isSatellite: false),
            .fastPath3
        )

        var hdrChanged = base
        hdrChanged.hdr = .on
        XCTAssertEqual(
            StreamReconfigureFastPath.classify(from: base, to: hdrChanged, isSatellite: true),
            .fastPath2
        )
        XCTAssertEqual(
            StreamReconfigureFastPath.classify(from: base, to: hdrChanged, isSatellite: false),
            .fastPath3
        )
    }

    func testResolveMoonlightConfigSupportsNativeAspectAnd240HzWithout60Or120Clamp() {
        let settings = StreamQuickSettings(
            resolution: .native,
            frameRate: .fps240,
            bitrate: .mbps180,
            codec: .av1,
            hdr: .on,
            audio: .surround71
        )
        let config = settings.resolveMoonlightConfig(
            displayWidth: 2796,
            displayHeight: 1290,
            displayMaxFps: 240,
            displaySupportsHdr10: true,
            deviceSupportsAv1: true,
            deviceMaxAudioChannels: 8,
            hostCodecSupport: MoonlightCodecSupport([.h264, .hevc, .hevcMain10, .av1Main8, .av1Main10])
        )
        XCTAssertEqual(config.width, 2796)
        XCTAssertEqual(config.height, 1290)
        XCTAssertEqual(config.fps, 240)
        XCTAssertTrue(config.hdr10)
        XCTAssertEqual(config.videoCodec, .av1)
        XCTAssertEqual(config.bitrateKbps, 180_000)
        XCTAssertEqual(config.audioChannels, 8)
    }
}
