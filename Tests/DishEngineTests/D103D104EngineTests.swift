// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// D-103 and D-104 engine tests covering:
/// - 3-tier persistent stores + tvOS `< 100 KB` `UserDefaults` footprint
/// - P0 `VideoToolboxDecoder` HDR10 -> SDR zero-latch revert
/// - Lock-free `PictureFrameMailbox` `HdrLuminanceMetadata` round-trip
/// - `ScreenHardwareCaps.viewerDescription` display + settings wiring
/// - D-104 `ScreenAppDto` / `ScreenLibraryResponse` / `ScreenWriteRequest` JSON contracts
final class D103D104EngineTests: XCTestCase {

    @MainActor
    func testThreeTierStoresPersistCleanlyAndStayFarUnder100KbTvOsBudget() throws {
        let defaults = try TestDefaults.fresh(self)

        let globalStore = GlobalStreamSettingsStore(defaults: defaults)
        let perPcStore = StreamQuickSettingsStore(defaults: defaults)
        let perGameStore = PerGameStreamSettingsStore(defaults: defaults)

        globalStore.update {
            $0.resolution = .p1440
            $0.frameRate = .fps120
            $0.hdr = .auto
        }
        perPcStore.updateSparse(for: "pc-living") {
            $0.codec = .av1
            $0.audio = .surround51
        }
        for idx in 0 ..< 60 {
            perGameStore.updateSparse(for: "pc-living", appId: "steam_\(100_000 + idx)") {
                $0.hdr = idx.isMultiple(of: 2) ? .on : .off
                $0.frameRate = .fps144
            }
        }

        let reloadedGlobal = GlobalStreamSettingsStore(defaults: defaults)
        let reloadedPc = StreamQuickSettingsStore(defaults: defaults)
        let reloadedGame = PerGameStreamSettingsStore(defaults: defaults)

        XCTAssertEqual(reloadedGlobal.settings.resolution, .p1440)
        XCTAssertEqual(reloadedPc.sparseSettings(for: "pc-living").codec, .av1)
        XCTAssertEqual(reloadedGame.sparseSettings(for: "pc-living", appId: "steam_100000").hdr, .on)
        XCTAssertEqual(reloadedGame.customAppIds(for: "pc-living").count, 60)

        let plistData = try PropertyListSerialization.data(
            fromPropertyList: defaults.dictionaryRepresentation(),
            format: .binary,
            options: 0
        )
        XCTAssertLessThan(plistData.count, 100_000, "All 3 stores + 60 games must stay well under tvOS 100 KB target")
    }

    func testVideoToolboxDecoderHdr10StateIsMutableAndRevertsCleanlyToSdr() {
        let mailbox = PictureFrameMailbox()
        let decoder = VideoToolboxDecoder(
            codec: .hevc,
            streamHdr10: true,
            mailbox: mailbox,
            onDecoded: { _ in },
            onFatalError: {}
        )
        XCTAssertTrue(decoder.isStreamHdr10Enabled, "Initial HDR10 stream should report HDR10")

        decoder.setStreamHdr10(false)
        XCTAssertFalse(decoder.isStreamHdr10Enabled, "P0 fix: mid-stream HDR10 -> SDR must never stay latched to HDR10")

        decoder.setStreamHdr10(true)
        XCTAssertTrue(decoder.isStreamHdr10Enabled, "Mid-stream SDR -> HDR10 must activate HDR10 cleanly")
        decoder.invalidate()
    }

    func testPictureFrameMailboxPacksAndUnpacksHdrLuminanceMetadataLockFree() {
        let mailbox = PictureFrameMailbox()
        XCTAssertNil(mailbox.currentHdrMetadata())

        let meta = HdrLuminanceMetadata(
            maxDisplayLuminance: 1000,
            minDisplayLuminance: 50,
            maxContentLightLevel: 800,
            maxFrameAverageLightLevel: 400
        )
        mailbox.setHdrMetadata(meta)
        XCTAssertEqual(mailbox.currentHdrMetadata(), meta)

        mailbox.setHdrMetadata(nil)
        XCTAssertNil(mailbox.currentHdrMetadata())
    }

    func testViewerDescriptionAdvertisesTrueHardwareCeilingsWithoutClampingAndLiveCodecSwitch() throws {
        let display = ScreenDisplayMetrics(
            widthPx: 3840,
            heightPx: 2160,
            maxFps: 120,
            maxEdrHeadroom: 2.0,
            currentEdrHeadroom: 1.8,
            hdrModes: ["hdr10", "hlg"]
        )
        // Launch-time quickSettings request a lower profile (1080p60 SDR Stereo H.264),
        // yet `viewer` MUST advertise true hardware ceilings so Satellite's `baseViewer`
        // allows live mid-stream upgrades back to 4K120 HDR10 AV1 7.1!
        let restrictedLaunchSettings = StreamQuickSettings(
            resolution: .p1080,
            frameRate: .fps60,
            bitrate: .mbps20,
            pacingMode: .smooth,
            codec: .h264,
            color: .yuv420,
            hdr: .off,
            audio: .stereo,
            displayStrategy: .virtual,
            sessionMode: .game
        )
        let viewer = ScreenHardwareCaps.viewerDescription(
            port: 54321,
            viewerSalt: Data(repeating: 0xAB, count: 16),
            display: display,
            maxAudioChannels: 8,
            hevcHardwareDecode: true,
            av1HardwareDecode: true,
            hevc444HardwareDecode: true,
            quickSettings: restrictedLaunchSettings
        )
        XCTAssertEqual(viewer.display.width, 3840)
        XCTAssertEqual(viewer.display.height, 2160)
        XCTAssertEqual(viewer.display.refreshHz, 120)
        XCTAssertTrue(viewer.display.hdr10)
        XCTAssertEqual(viewer.audio.maxChannels, 8)
        XCTAssertEqual(viewer.video.map(\.codec), ["av1", "hevc", "h264"])
        XCTAssertEqual(viewer.video.first(where: { $0.codec == "hevc" })?.chroma, ["420", "444"])
        XCTAssertEqual(viewer.video.first(where: { $0.codec == "hevc" })?.hdr10, true)
        XCTAssertGreaterThanOrEqual(viewer.video.first?.maxFps ?? 0, 120)
        XCTAssertTrue(viewer.liveCodecSwitch)

        let data = try JSONEncoder().encode(viewer)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["liveCodecSwitch"] as? Bool, true)
    }

    func testD104LibraryResponseDecodesRichMetadataAndArtManifest() throws {
        let libraryJSON = """
        {
          "scanning": true,
          "etag": "\\"lib-42\\"",
          "apps": [
            {
              "id": "steam_1145350",
              "kind": "game",
              "name": "Hades II",
              "sortTitle": "hades 2",
              "source": "steam",
              "installed": true,
              "running": true,
              "hasArt": true,
              "lastPlayed": 1700000000,
              "playtimeMinutes": 420,
              "sizeOnDiskBytes": 8589934592,
              "releaseYear": 2025,
              "genres": ["Action", "Roguelike"],
              "favorite": true,
              "hdrSupported": true,
              "art": {
                "cover": { "available": true, "etag": "\\"c1\\"", "aspect": "2:3" },
                "hero": { "available": true, "etag": "\\"h1\\"", "aspect": "16:9" }
              }
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(ScreenLibraryResponse.self, from: Data(libraryJSON.utf8))
        XCTAssertTrue(decoded.scanning)
        XCTAssertEqual(decoded.etag, "\"lib-42\"")
        let app = try XCTUnwrap(decoded.apps.first)
        XCTAssertEqual(app.sortTitle, "hades 2")
        XCTAssertEqual(app.playtimeMinutes, 420)
        XCTAssertEqual(app.sizeOnDiskBytes, 8_589_934_592)
        XCTAssertEqual(app.releaseYear, 2025)
        XCTAssertEqual(app.genres, ["Action", "Roguelike"])
        XCTAssertTrue(app.favorite)
        XCTAssertTrue(app.hdrSupported)
        XCTAssertEqual(app.art?.cover?.etag, "\"c1\"")
        XCTAssertEqual(app.art?.hero?.etag, "\"h1\"")
    }

    func testScreenAppDtoDecodesIso8601TimestampsWithAndWithoutFractionalSeconds() throws {
        let json = """
        {
          "apps": [
            { "id": "whole", "name": "Whole", "lastPlayed": "2026-11-19T21:04:11Z" },
            { "id": "frac", "name": "Frac", "lastPlayed": "2026-11-19T21:04:11.500Z" },
            { "id": "bad", "name": "Bad", "lastPlayed": "not-a-timestamp" }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(ScreenLibraryResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.apps.count, 3)
        XCTAssertEqual(try XCTUnwrap(decoded.apps[0].lastPlayed), 1_795_122_251, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(decoded.apps[1].lastPlayed), 1_795_122_251.5, accuracy: 0.001)
        XCTAssertNil(decoded.apps[2].lastPlayed)
    }

    func testLiveQuickSettingsWriteRequestEmitsAutoResetsAndTopLevelSessionModeEvenForDefaults() throws {
        let write = ScreenWriteRequest(
            keep: 99,
            sessionMode: .auto,
            quickSettings: .defaults,
            displayWidth: 3840,
            displayHeight: 2160,
            includeAutoResets: true
        )
        let writeData = try JSONEncoder().encode(write)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: writeData) as? [String: Any])
        XCTAssertEqual(obj["keep"] as? Int, 99)
        XCTAssertEqual(obj["sessionMode"] as? String, "auto")
        let qs = try XCTUnwrap(obj["quickSettings"] as? [String: Any], "Live reset to defaults must never drop quickSettings")
        XCTAssertEqual(qs["maxWidth"] as? Int, 0)
        XCTAssertEqual(qs["maxHeight"] as? Int, 0)
        XCTAssertEqual(qs["maxFps"] as? Int, 0)
        XCTAssertEqual(qs["maxBitrateKbps"] as? Int, 0)
        XCTAssertEqual(qs["audioChannels"] as? Int, 0)
        XCTAssertEqual(qs["codec"] as? String, "auto")
        XCTAssertEqual(qs["hdr"] as? String, "auto")
        XCTAssertEqual(qs["displayStrategy"] as? String, "auto")
        XCTAssertEqual(qs["chroma"] as? String, "420")
        XCTAssertEqual(qs["pacingMode"] as? String, "balanced")
        XCTAssertNil(qs["sessionMode"])
    }

    private static let d103CapabilitiesJSON = """
    {
      "protocolVersion": 7,
      "serverVersion": "2.8.0",
      "host": {
        "screen": {
          "supported": true,
          "available": true,
          "hdr10Supported": true,
          "codecs": ["hevc", "h264", "pyrowave"],
          "encoders": [
            {"codec": "hevc", "maxWidth": 3840, "maxHeight": 2160, "hdr10": true, "chroma444": false},
            {"codec": "h264", "maxWidth": 3840, "maxHeight": 2160, "hdr10": false, "chroma444": false}
          ],
          "chroma444": false,
          "pyrowave": true,
          "virtualDisplayMaxWidth": 3840,
          "virtualDisplayMaxHeight": 2160,
          "virtualDisplayMaxRefreshHz": 120,
          "physicalMaxRefreshHz": 60,
          "liveReconfigureSupported": true,
          "pacingModes": ["lowest_latency", "balanced", "smooth"],
          "maxAudioChannels": 8,
          "librarySupported": true,
          "forceCloseSupported": true
        }
      }
    }
    """

    func testServerHostScreenCapabilitiesDecodesAllD103Fields() throws {
        let caps = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(Self.d103CapabilitiesJSON.utf8))
        let screen = caps.host.screen
        XCTAssertEqual(screen.codecs, ["hevc", "h264", "pyrowave"])
        XCTAssertEqual(screen.encoders.count, 2)
        XCTAssertEqual(screen.encoders[0].maxWidth, 3840)
        XCTAssertFalse(screen.chroma444)
        XCTAssertTrue(screen.pyrowave)
        XCTAssertEqual(screen.virtualDisplayMaxWidth, 3840)
        XCTAssertEqual(screen.virtualDisplayMaxHeight, 2160)
        XCTAssertEqual(screen.virtualDisplayMaxRefreshHz, 120)
        XCTAssertEqual(screen.physicalMaxRefreshHz, 60)
        XCTAssertTrue(screen.liveReconfigureSupported)
        XCTAssertEqual(screen.pacingModes, ["lowest_latency", "balanced", "smooth"])
        XCTAssertEqual(screen.maxAudioChannels, 8)
        XCTAssertTrue(screen.librarySupported)
        XCTAssertTrue(screen.forceCloseSupported)
    }

    func testStreamCapabilityGateExcludesPyroWaveAndIntersectsHostCapabilities() throws {
        let caps = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(Self.d103CapabilitiesJSON.utf8))
        let display = ScreenDisplayMetrics(widthPx: 3840, heightPx: 2160, maxFps: 240, maxEdrHeadroom: 2.0)
        let gate = StreamCapabilityGate.resolve(
            display: display,
            hostScreen: caps.host.screen,
            deviceAv1: true,
            deviceHevc: true,
            deviceChroma444: true
        )
        XCTAssertEqual(gate.allowedCodecs, [.auto, .hevc, .h264], "Must exclude PyroWave AND host-unsupported AV1")
        XCTAssertFalse(gate.allowedCodecs.contains(.pyrowave))
        XCTAssertEqual(gate.allowedColorModes, [.yuv420], "Host chroma444=false must gate out 4:4:4")
        XCTAssertEqual(gate.allowedHdrModes, [.auto, .on, .off])
        XCTAssertEqual(gate.maxRefreshHz, 120)
        XCTAssertFalse(gate.allowedFrameRates.contains(.fps144))
        XCTAssertTrue(gate.allowedFrameRates.contains(.fps120))
    }
}
