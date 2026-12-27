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
        let suiteName = "dish.engine.tests.d103.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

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

    func testViewerDescriptionCarriesTrueNativeDisplayAndQuickSettings() {
        let display = ScreenDisplayMetrics(
            widthPx: 2796,
            heightPx: 1290,
            maxFps: 120,
            maxEdrHeadroom: 2.0,
            currentEdrHeadroom: 1.8,
            hdrModes: ["hdr10", "hlg"]
        )
        let settings = StreamQuickSettings(
            resolution: .p4k,
            frameRate: .fps144,
            bitrate: .mbps80,
            pacingMode: .smooth,
            codec: .hevc,
            color: .yuv444,
            hdr: .on,
            audio: .surround51,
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
            quickSettings: settings
        )
        XCTAssertEqual(viewer.display.width, 3840)
        XCTAssertEqual(viewer.display.height, 2160)
        XCTAssertEqual(viewer.display.refreshHz, 144)
        XCTAssertEqual(viewer.display.hdr10, true)
        XCTAssertEqual(viewer.audio.maxChannels, 6)
        XCTAssertEqual(viewer.video.first?.codec, "hevc")
        XCTAssertEqual(viewer.video.first?.maxFps, 144)
        XCTAssertEqual(viewer.video.first?.chroma, ["444", "420"])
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

    func testLiveQuickSettingsWriteRequestEncodesZeroBitrateAutoReset() throws {
        let write = ScreenWriteRequest(
            keep: 99,
            quickSettings: StreamQuickSettings(hdr: .off),
            displayWidth: 1920,
            displayHeight: 1080,
            includeZeroBitrateForAuto: true
        )
        let writeData = try JSONEncoder().encode(write)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: writeData) as? [String: Any])
        XCTAssertEqual(obj["keep"] as? Int, 99)
        let qs = try XCTUnwrap(obj["quickSettings"] as? [String: Any])
        XCTAssertEqual(qs["hdr"] as? String, "off")
        XCTAssertEqual(qs["maxBitrateKbps"] as? Int, 0)
    }
}
