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
        live.bitrate = .mbps150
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
        XCTAssertEqual(resolved.bitrate, .mbps150)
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

    func testSatelliteWireDtoEncodesExactKeysAndOmitsSessionMode() throws {
        let settings = StreamQuickSettings(
            resolution: .p4k,
            frameRate: .fps144,
            bitrate: .auto,
            pacingMode: .smooth,
            codec: .hevc,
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
            includeAutoResets: true
        )
        let data = try JSONEncoder().encode(wire)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["maxWidth"] as? Int, 3840)
        XCTAssertEqual(obj["maxHeight"] as? Int, 2160)
        XCTAssertEqual(obj["maxFps"] as? Int, 144)
        XCTAssertEqual(obj["maxBitrateKbps"] as? Int, 0)
        XCTAssertEqual(obj["hdr"] as? String, "hdr10")
        XCTAssertEqual(obj["codec"] as? String, "hevc")
        XCTAssertEqual(obj["chroma"] as? String, "444")
        XCTAssertEqual(obj["audioChannels"] as? Int, 8)
        XCTAssertEqual(obj["pacingMode"] as? String, "smooth")
        XCTAssertEqual(obj["displayStrategy"] as? String, "physical")
        XCTAssertNil(obj["sessionMode"], "sessionMode belongs at top level on ScreenWriteRequest, never inside quickSettings")
    }

    func testSatelliteWireDtoEmitsAutoResetSentinelsAndMapsPyroWaveToAuto() throws {
        let resetWire = ScreenQuickSettingsWireDto(
            resolved: .defaults,
            displayWidth: 3840,
            displayHeight: 2160,
            includeAutoResets: true
        )
        let resetData = try JSONEncoder().encode(resetWire)
        let resetObj = try XCTUnwrap(JSONSerialization.jsonObject(with: resetData) as? [String: Any])
        XCTAssertEqual(resetObj["maxWidth"] as? Int, 0)
        XCTAssertEqual(resetObj["maxHeight"] as? Int, 0)
        XCTAssertEqual(resetObj["maxFps"] as? Int, 0)
        XCTAssertEqual(resetObj["maxBitrateKbps"] as? Int, 0)
        XCTAssertEqual(resetObj["audioChannels"] as? Int, 0)
        XCTAssertEqual(resetObj["codec"] as? String, "auto")
        XCTAssertEqual(resetObj["hdr"] as? String, "auto")
        XCTAssertEqual(resetObj["displayStrategy"] as? String, "auto")
        XCTAssertEqual(resetObj["chroma"] as? String, "420")
        XCTAssertEqual(resetObj["pacingMode"] as? String, "balanced")
        XCTAssertNil(resetObj["sessionMode"])

        let pyroWire = ScreenQuickSettingsWireDto(
            resolved: StreamQuickSettings(codec: .pyrowave),
            displayWidth: 1920,
            displayHeight: 1080,
            includeAutoResets: true
        )
        XCTAssertEqual(pyroWire.codec, "auto")
    }

    func testAppArtworkValidationEnforcesSizeMagicBytesAndTopShelfFilename() {
        let png = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE,
            0x00, 0x00, 0x00, 0x01, 0x49, 0x44, 0x41, 0x54, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
        ])
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x02, 0xFF, 0xDA, 0x00, 0x02, 0x11, 0xFF, 0xD9])
        let webp = Data([
            0x52, 0x49, 0x46, 0x46, 0x14, 0x00, 0x00, 0x00,
            0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x20,
            0x08, 0x00, 0x00, 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08
        ])
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)
        let tiff = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
        let pdf = Data("%PDF-1.7\n".utf8)
        let exr = Data([0x76, 0x2F, 0x31, 0x01, 0x02, 0x00, 0x00, 0x00])

        XCTAssertTrue(AppArtworkValidation.isValidImagePayload(png))
        XCTAssertTrue(AppArtworkValidation.isValidImagePayload(jpeg))
        XCTAssertTrue(AppArtworkValidation.isValidImagePayload(webp))
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(Data()))
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(svg))
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(tiff))
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(pdf))
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(exr))

        let oversizedPng = png + Data(repeating: 0, count: AppArtworkValidation.maxImageBytes)
        XCTAssertFalse(AppArtworkValidation.isValidImagePayload(oversizedPng))

        XCTAssertTrue(AppArtworkValidation.isValidTopShelfFilename("0123456789abcdef.jpg"))
        XCTAssertTrue(AppArtworkValidation.isValidTopShelfFilename(String(repeating: "aB", count: 32) + ".jpg"))
        XCTAssertFalse(AppArtworkValidation.isValidTopShelfFilename("hades2.jpg"))
        XCTAssertFalse(AppArtworkValidation.isValidTopShelfFilename("../0123456789abcdef.jpg"))
        XCTAssertFalse(AppArtworkValidation.isValidTopShelfFilename("0123456789abcdef.png"))
        XCTAssertFalse(AppArtworkValidation.isValidTopShelfFilename("0123456789abcde.jpg"))
        XCTAssertFalse(AppArtworkValidation.isValidTopShelfFilename(String(repeating: "a", count: 65) + ".jpg"))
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
            bitrate: .mbps200,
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
        XCTAssertEqual(config.bitrateKbps, 200_000)
        XCTAssertEqual(config.audioChannels, 8)
    }

    func testCanonicalElevenStopBitrateLadderLosslessLegacyDecodeAndSoundStrategyFastPath1() throws {
        XCTAssertEqual(
            StreamBitratePreset.allCases.map { $0.mbps ?? 0 },
            [0, 5, 10, 20, 35, 50, 80, 100, 150, 200, 250]
        )

        let legacy180 = Data(#"{"bitrate":"mbps180"}"#.utf8)
        let decoded180 = try JSONDecoder().decode(StreamQuickSettings.self, from: legacy180)
        XCTAssertEqual(decoded180.effectiveBitrateKbps, 180_000)
        XCTAssertEqual(decoded180.bitrate, .mbps150)

        let legacy120 = Data(#"{"bitrate":"mbps120"}"#.utf8)
        let decoded120 = try JSONDecoder().decode(StreamQuickSettings.self, from: legacy120)
        XCTAssertEqual(decoded120.effectiveBitrateKbps, 120_000)
        XCTAssertEqual(decoded120.bitrate, .mbps100)

        let base = StreamQuickSettings.defaults
        var withSoundStrategy = base
        withSoundStrategy.soundStrategy = .virtualSink
        withSoundStrategy.hdr = .off
        XCTAssertEqual(
            StreamReconfigureFastPath.classify(from: base, to: StreamQuickSettings(soundStrategy: .virtualSink), isSatellite: true),
            .fastPath1
        )
        XCTAssertEqual(
            StreamReconfigureFastPath.classify(from: base, to: StreamQuickSettings(soundStrategy: .virtualSink), isSatellite: false),
            .none
        )
        XCTAssertEqual(
            StreamReconfigureFastPath.classify(from: base, to: withSoundStrategy, isSatellite: false),
            .fastPath3
        )
        let wire = ScreenQuickSettingsWireDto(
            resolved: withSoundStrategy,
            displayWidth: 1920,
            displayHeight: 1080,
            includeAutoResets: true
        )
        XCTAssertEqual(wire.soundStrategy, "virtual_sink")
        XCTAssertEqual(wire.hdr, "sdr")
    }
}
