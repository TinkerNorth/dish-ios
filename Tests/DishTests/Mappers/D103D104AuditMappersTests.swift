// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation
import XCTest
@testable import Dish

/// Regression tests covering adversarial audit P0/P1 fixes across iOS mappers,
/// `PictureRenderDriver` mode/redraw safety, `StreamCapabilityGate`, and `AppArtworkCache`.
final class D103D104AuditMappersTests: XCTestCase {

    private let pc = ConnectionFact(
        id: "pc-1",
        name: "Living Room PC",
        address: "192.168.1.50",
        kind: .satellite,
        state: .online(latencyMs: 3, controllers: 1)
    )

    // MARK: - P0 #3: PictureRenderDriver Pixel-Format Skip & Static Redraw

    func testPictureRenderModePolicySkipsOnTenBitOrChromaMismatchAtSameLayerFormat() {
        let sdr8Bit = PictureMetalSurfaceMode(
            layerPixelFormat: .bgra8Unorm,
            wantsExtendedDynamicRange: false,
            usesPqColorSpace: false,
            usesTenBitInput: false,
            isChroma444: false,
            toneMapsHdrToSdr: false
        )
        let hdrToneMap10Bit = PictureMetalSurfaceMode(
            layerPixelFormat: .bgra8Unorm,
            wantsExtendedDynamicRange: false,
            usesPqColorSpace: false,
            usesTenBitInput: true,
            isChroma444: false,
            toneMapsHdrToSdr: true
        )
        let sdr444 = PictureMetalSurfaceMode(
            layerPixelFormat: .bgra8Unorm,
            wantsExtendedDynamicRange: false,
            usesPqColorSpace: false,
            usesTenBitInput: false,
            isChroma444: true,
            toneMapsHdrToSdr: false
        )

        XCTAssertTrue(
            PictureRenderModePolicy.shouldSkipDraw(desired: hdrToneMap10Bit, applied: sdr8Bit),
            "Must skip draw when usesTenBitInput differs even if both use .bgra8Unorm"
        )
        XCTAssertTrue(
            PictureRenderModePolicy.shouldSkipDraw(desired: sdr444, applied: sdr8Bit),
            "Must skip draw when chroma 4:4:4 input format differs"
        )
        XCTAssertFalse(PictureRenderModePolicy.shouldSkipDraw(desired: sdr8Bit, applied: sdr8Bit))

        let control = PictureRenderControl(
            maxFps: 60,
            edrHeadroom: 1.0,
            initialMode: sdr8Bit,
            onRequestSurfaceMode: { _, _ in }
        )
        XCTAssertFalse(control.consumeRedrawPending())
        control.noteAppliedMode(hdrToneMap10Bit, hdrMetadataWord: 0)
        XCTAssertEqual(control.appliedMode, hdrToneMap10Bit)
        XCTAssertTrue(control.consumeRedrawPending(), "noteAppliedMode must schedule an immediate static-screen redraw")
        XCTAssertFalse(control.consumeRedrawPending(), "consumeRedrawPending must reset atomically after read")
    }

    // MARK: - P0 #5: Codec Picker Excludes PyroWave & Gates by Capabilities

    func testStreamQuickSettingsExcludesPyroWaveAndIntersectsCapabilities() {
        let gate = StreamCapabilityGate(
            supportsAv1: false,
            supportsHevc: true,
            supportsHdr10: false,
            supportsChroma444: false,
            maxRefreshHz: 60
        )
        let state = streamQuickSettingsState(
            current: .defaults,
            display: ScreenDisplayMetrics(widthPx: 1920, heightPx: 1080, maxFps: 60),
            capabilities: gate
        )
        XCTAssertEqual(state.codecs.map(\.value), [.auto, .hevc, .h264])
        XCTAssertFalse(state.codecs.contains(where: { $0.value == .pyrowave }))
        XCTAssertEqual(state.hdrModes.map(\.value), [.auto, .off])
        XCTAssertEqual(state.colorModes.map(\.value), [.yuv420])
        XCTAssertEqual(state.frameRates.map(\.value), [.auto, .fps30, .fps60])
    }

    // MARK: - P0 #7 & P1 #1: Hidden Filtering + art.<variant>.available == false

    private func sampleAuditApps() -> [ScreenAppDto] {
        [
            ScreenAppDto(id: "desktop", kind: "desktop", name: "Desktop", source: "system"),
            ScreenAppDto(
                id: "hades2",
                kind: "game",
                name: "Hades II",
                source: "steam",
                hasArt: true,
                artEtag: "\"cover-fallback\"",
                art: ScreenAppArtDto(
                    cover: ScreenAppArtVariantDto(available: true, etag: "\"cover-1\"", aspect: "2:3"),
                    hero: ScreenAppArtVariantDto(available: false, etag: nil, aspect: "16:9"),
                    logo: ScreenAppArtVariantDto(available: false, etag: nil, aspect: nil)
                )
            ),
            ScreenAppDto(
                id: "noart",
                kind: "game",
                name: "No Art",
                source: "steam",
                hasArt: false,
                art: ScreenAppArtDto(
                    cover: ScreenAppArtVariantDto(available: false),
                    hero: ScreenAppArtVariantDto(available: false)
                )
            ),
            ScreenAppDto(id: "hidden-tool", kind: "game", name: "Secret", source: "gog", hidden: true)
        ]
    }

    func testPlayCardAndLibraryFilterHiddenAppsAndRespectArtAvailabilityFalse() {
        let apps = sampleAuditApps()
        var screenState = ScreenStateResponse()
        screenState.apps = apps
        let fact = PcScreenFact(
            id: "pc-1",
            pcName: "Living Room PC",
            linkState: .connected,
            screenGranted: true,
            state: screenState
        )
        let card = playCardState(fact, connection: pc)
        XCTAssertEqual(card.tiles.map(\.id), ["desktop", "hades2", "noart"])
        XCTAssertEqual(card.tiles[1].artworkRequest?.kind, .cover)
        XCTAssertNil(card.tiles[2].artworkRequest, "available: false cover must not emit artwork request")

        let lib = gameLibraryPageState(
            pcId: "pc-1",
            paired: [pc],
            apps: apps,
            customSettingsAppIds: [],
            scanning: false,
            searchQuery: "",
            selectedFilter: .all,
            selectedSort: .recommended
        )
        XCTAssertFalse(lib.posterGames.contains(where: { $0.id == "hidden-tool" }))
        XCTAssertFalse(lib.filters.contains(where: { $0.filter == .source("gog") }))
        XCTAssertNil(lib.posterGames.first(where: { $0.id == "noart" })?.artworkRequest)
    }

    func testGameDetailFallsBackFromUnavailableHeroToCoverAndOmitsUnavailableLogo() {
        let detail = gameDetailSheetState(
            pcId: "pc-1",
            appId: "hades2",
            paired: [pc],
            apps: sampleAuditApps(),
            resolvedSettings: .defaults,
            sparseOverrides: .empty,
            inheritedSettings: .defaults
        )
        XCTAssertEqual(detail.heroRequest?.kind, .cover)
        XCTAssertEqual(detail.heroRequest?.etag, "\"cover-1\"")
        XCTAssertNil(detail.logoRequest, "available: false logo must not emit 404 request")
    }

    // MARK: - P0 #4 & P1 #2: AppArtworkCache Security, Dedup, Nil-ETag TTL, TopShelf Hygiene

    private actor CountingFetchSpy {
        private(set) var count = 0

        func bump() -> Int {
            count += 1
            return count
        }
    }

    func testArtworkCacheCoalescesMultiSizeFetchesAndUsesNilEtagDiskTtl() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dish-art-dedup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = AppArtworkCache(directory: dir)
        let pngBytes = try makeTinyPngData()
        let spy = CountingFetchSpy()

        async let small = cache.image(pcId: "pc-1", appId: "hades2", kind: .cover, etag: nil, maxPixelSize: 320) { _ in
            _ = await spy.bump()
            try? await Task.sleep(nanoseconds: 40_000_000)
            return AppArtworkFetchResult(data: pngBytes, etag: nil, notModified: false)
        }
        async let large = cache.image(pcId: "pc-1", appId: "hades2", kind: .cover, etag: nil, maxPixelSize: 960) { _ in
            _ = await spy.bump()
            try? await Task.sleep(nanoseconds: 40_000_000)
            return AppArtworkFetchResult(data: pngBytes, etag: nil, notModified: false)
        }
        let (img1, img2) = await (small, large)
        XCTAssertNotNil(img1)
        XCTAssertNotNil(img2)
        let fetches = await spy.count
        XCTAssertEqual(fetches, 1, "Multi-size concurrent fetches for the same artwork must share ONE download")

        let coldCache = AppArtworkCache(directory: dir)
        let fromDisk = await coldCache.image(pcId: "pc-1", appId: "hades2", kind: .cover, etag: nil, maxPixelSize: 480) { _ in
            _ = await spy.bump()
            return AppArtworkFetchResult()
        }
        XCTAssertNotNil(fromDisk)
        let fetchesAfterDiskHit = await spy.count
        XCTAssertEqual(fetchesAfterDiskHit, 1, "Fresh nil-ETag disk entry must satisfy 24 h TTL without re-fetching")
    }

    func testArtworkCacheRejectsNonImagePayloadsAndPrunesTopShelfOrphans() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dish-art-sec-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = AppArtworkCache(directory: dir)
        let pngBytes = try makeTinyPngData()

        let svgData = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)
        XCTAssertNil(AppArtworkCache.downsample(data: svgData, maxPixelSize: 256))
        let rejected = await cache.image(pcId: "pc-1", appId: "evil-svg", kind: .cover, etag: nil, maxPixelSize: 256) { _ in
            AppArtworkFetchResult(data: svgData, etag: nil, notModified: false)
        }
        XCTAssertNil(rejected)
        let persistedSvg = await cache.cachedRawBytes(pcId: "pc-1", appId: "evil-svg", kind: .cover)
        XCTAssertNil(persistedSvg)

        let topShelfDir = dir.appendingPathComponent("TopShelfArt", isDirectory: true)
        XCTAssertFalse(AppArtworkCache.exportTopShelfThumbnail(from: pngBytes, to: topShelfDir, filename: "../escape.jpg"))
        XCTAssertFalse(AppArtworkCache.exportTopShelfThumbnail(from: pngBytes, to: topShelfDir, filename: "hades2.jpg"))
        let goodFile = "\(AppArtworkCache.stableHashKey(pcId: "pc-1", appId: "hades2", kind: .cover)).jpg"
        let orphanFile = "\(AppArtworkCache.stableHashKey(pcId: "pc-1", appId: "removed", kind: .cover)).jpg"
        XCTAssertTrue(AppArtworkCache.exportTopShelfThumbnail(from: pngBytes, to: topShelfDir, filename: goodFile))
        XCTAssertTrue(AppArtworkCache.exportTopShelfThumbnail(from: pngBytes, to: topShelfDir, filename: orphanFile))
        AppArtworkCache.pruneTopShelfDirectory(topShelfDir, keeping: [goodFile])
        XCTAssertTrue(FileManager.default.fileExists(atPath: topShelfDir.appendingPathComponent(goodFile).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: topShelfDir.appendingPathComponent(orphanFile).path))
    }

    private func makeTinyPngData() throws -> Data {
        let b64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        return try XCTUnwrap(Data(base64Encoded: b64))
    }
}
