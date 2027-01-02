// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation
import Synchronization
import XCTest
@testable import Dish

/// D-103 / D-104 mapper tests covering `GameLibraryPage`, `GameDetailSheet`,
/// `StreamQuickSettingsSheet` 10-knob + live session promotion, and `AppArtworkCache`.
final class GameLibraryMappersTests: XCTestCase {

    private let pc = ConnectionFact(
        id: "pc-1",
        name: "Living Room PC",
        address: "192.168.1.50",
        kind: .satellite,
        state: .online(latencyMs: 3, controllers: 1)
    )

    private func hadesApp() -> ScreenAppDto {
        ScreenAppDto(
            id: "hades2",
            kind: "game",
            name: "Hades II",
            running: true,
            source: "steam",
            hasArt: true,
            artEtag: "\"etag-hades\"",
            lastPlayed: 1_700_000_000,
            playtimeMinutes: 420,
            sizeOnDiskBytes: 8_589_934_592,
            releaseYear: 2025,
            genres: ["Action", "Roguelike"],
            hdrSupported: true,
            art: ScreenAppArtDto(
                cover: ScreenAppArtVariantDto(available: true, etag: "\"cover-1\"", aspect: "2:3"),
                hero: ScreenAppArtVariantDto(available: true, etag: "\"hero-1\"", aspect: "16:9")
            )
        )
    }

    private func sampleApps() -> [ScreenAppDto] {
        [
            ScreenAppDto(id: "desktop", kind: "desktop", name: "Desktop", source: "system"),
            ScreenAppDto(id: "steamBigPicture", kind: "steamBigPicture", name: "Steam Big Picture", source: "steam", hasArt: true),
            hadesApp(),
            ScreenAppDto(
                id: "cyberpunk",
                kind: "game",
                name: "Cyberpunk 2077",
                source: "gog",
                hasArt: true,
                lastPlayed: 1_700_050_000,
                playtimeMinutes: 1800,
                releaseYear: 2020,
                genres: ["RPG"],
                hdrSupported: true
            ),
            ScreenAppDto(
                id: "indie",
                kind: "game",
                name: "Balatro",
                source: "steam",
                hasArt: false,
                lastPlayed: 1_699_000_000,
                playtimeMinutes: 90
            )
        ]
    }

    func testLibrarySeparatesLaunchersAndPostersWithDeterministicSortAndMaxTwoPills() {
        let state = gameLibraryPageState(
            pcId: "pc-1",
            paired: [pc],
            apps: sampleApps(),
            customSettingsAppIds: ["hades2"],
            scanning: false,
            searchQuery: "",
            selectedFilter: .all,
            selectedSort: .recommended
        )

        XCTAssertEqual(state.title, "Living Room PC")
        XCTAssertEqual(state.pinnedLaunchers.map(\.id), ["desktop", "steamBigPicture"])
        XCTAssertTrue(state.pinnedLaunchers.allSatisfy(\.isWidescreen))
        XCTAssertEqual(state.posterGames.map(\.id), ["hades2", "cyberpunk", "indie"])
        XCTAssertEqual(state.posterGames[0].artworkRequest?.kind, .cover)
        XCTAssertEqual(state.posterGames[0].artworkRequest?.etag, "\"cover-1\"")
        XCTAssertNil(state.posterGames[2].artworkRequest, "App without offline art uses deterministic fallback")
        for card in state.posterGames {
            XCTAssertLessThanOrEqual(card.pills.count, 2, "D-104 caps card corner pills at 2")
        }
        XCTAssertEqual(state.posterGames[0].pills.map(\.id), ["running", "custom"])
    }

    func testLibraryFiltersBySourceCustomSettingsAndSearchWithEmptyRecovery() {
        let gogOnly = gameLibraryPageState(
            pcId: "pc-1",
            paired: [pc],
            apps: sampleApps(),
            customSettingsAppIds: ["hades2"],
            scanning: false,
            searchQuery: "",
            selectedFilter: .source("gog"),
            selectedSort: .nameAscending
        )
        XCTAssertEqual(gogOnly.posterGames.map(\.id), ["cyberpunk"])
        XCTAssertTrue(gogOnly.pinnedLaunchers.isEmpty)

        let customOnly = gameLibraryPageState(
            pcId: "pc-1",
            paired: [pc],
            apps: sampleApps(),
            customSettingsAppIds: ["hades2"],
            scanning: false,
            searchQuery: "",
            selectedFilter: .customSettings,
            selectedSort: .recommended
        )
        XCTAssertEqual(customOnly.posterGames.map(\.id), ["hades2"])

        let empty = gameLibraryPageState(
            pcId: "pc-1",
            paired: [pc],
            apps: sampleApps(),
            customSettingsAppIds: [],
            scanning: false,
            searchQuery: "nonexistent-title",
            selectedFilter: .all,
            selectedSort: .recommended
        )
        XCTAssertTrue(empty.showsEmptyState)
        XCTAssertEqual(empty.emptyTitle, "No matching apps")
        XCTAssertEqual(empty.clearFiltersTitle, "Clear filters")
    }

    func testGameDetailSheetMapsHeroMetadataAndSparsePerGameBadges() {
        var sparse = SparseStreamSettings.empty
        sparse.hdr = .on
        sparse.frameRate = .fps120
        let inherited = StreamQuickSettings.defaults
        let resolved = StreamSettingsCascade.resolve(global: inherited, perGame: sparse)
        let display = ScreenDisplayMetrics(widthPx: 2796, heightPx: 1290, maxFps: 120, maxEdrHeadroom: 2.0)

        let state = gameDetailSheetState(
            pcId: "pc-1",
            appId: "hades2",
            paired: [pc],
            apps: sampleApps(),
            resolvedSettings: resolved,
            sparseOverrides: sparse,
            inheritedSettings: inherited,
            displayMetrics: display,
            now: Date(timeIntervalSince1970: 1_700_003_600)
        )

        XCTAssertEqual(state.title, "Hades II")
        XCTAssertEqual(state.closeTitle, "Close app")
        XCTAssertEqual(state.heroRequest?.kind, .hero)
        XCTAssertEqual(state.heroRequest?.etag, "\"hero-1\"")
        XCTAssertTrue(state.hasMetadata)
        XCTAssertTrue(state.metadataRows.contains { $0.id == "year" && $0.value == "2025" })
        XCTAssertTrue(state.metadataRows.contains { $0.id == "genres" && $0.value == "Action, Roguelike" })
        XCTAssertEqual(state.quickSettings.badge(for: .hdr)?.isCustom, true)
        XCTAssertEqual(state.quickSettings.badge(for: .frameRate)?.isCustom, true)
        XCTAssertEqual(state.quickSettings.badge(for: .resolution)?.isCustom, false)
        XCTAssertEqual(state.quickSettings.autoSummary, "Auto (2796×1290 · 120 Hz · HDR10)")
        XCTAssertTrue(state.quickSettings.canReset)
    }

    func testLiveQuickSettingsStateSurfacesSessionPromotionAndApplyingBanners() {
        let display = ScreenDisplayMetrics(widthPx: 3840, heightPx: 2160, maxFps: 120, maxEdrHeadroom: 2.0)
        let picture = ActivePictureFacts(
            pcId: "pc-1",
            pcName: "Living Room PC",
            appId: "hades2",
            appName: "Hades II",
            appIsDesktop: false,
            displayMetrics: display,
            quickSettings: StreamQuickSettings(hdr: .on)
        )
        var overlay = PlayOverlayFacts(status: .applying, hasLiveSessionOverrides: true, hasLiveVideoOverrides: true)
        let cover = pictureCoverState(picture: picture, overlay: overlay, activeScreen: .picture)
        XCTAssertEqual(cover?.banner?.text, "Applying…")
        XCTAssertEqual(cover?.overlay.quickSettings.scopeFooter, "This session")
        XCTAssertEqual(cover?.overlay.quickSettings.saveForGameTitle, "Save video for this game")
        XCTAssertEqual(cover?.overlay.quickSettings.saveForPcTitle, "Save video for this PC")
        XCTAssertTrue(cover?.overlay.quickSettings.canSaveSession == true)

        overlay.status = .switching
        XCTAssertEqual(pictureBannerState(picture: picture, overlay: overlay)?.text, "Switching…")
    }

    private actor ArtworkFetchSpy {
        private(set) var count = 0
        private(set) var lastIfNoneMatch: String?

        func record(etag: String?) {
            count += 1
            lastIfNoneMatch = etag
        }
    }

    func testAppArtworkCacheHitsL1MemoryAndRevalidatesDiskWith304() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dish-art-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = AppArtworkCache(directory: dir)
        let pngBytes = try makeTinyPngData()
        let spy = ArtworkFetchSpy()

        let first = await cache.image(pcId: "pc-1", appId: "hades2", kind: .cover, etag: "\"v1\"", maxPixelSize: 256) { etag in
            await spy.record(etag: etag)
            return AppArtworkFetchResult(data: pngBytes, etag: "\"v1\"", notModified: false)
        }
        XCTAssertNotNil(first)
        let firstCount = await spy.count
        XCTAssertEqual(firstCount, 1)

        let second = await cache.image(pcId: "pc-1", appId: "hades2", kind: .cover, etag: "\"v1\"", maxPixelSize: 256) { etag in
            await spy.record(etag: etag)
            return AppArtworkFetchResult()
        }
        XCTAssertNotNil(second)
        let secondCount = await spy.count
        XCTAssertEqual(secondCount, 1)

        let coldCache = AppArtworkCache(directory: dir)
        let third = await coldCache.image(pcId: "pc-1", appId: "hades2", kind: .cover, etag: nil, maxPixelSize: 256) { etag in
            await spy.record(etag: etag)
            return AppArtworkFetchResult(data: nil, etag: etag, notModified: true)
        }
        XCTAssertNotNil(third)
        let capturedIfNoneMatch = await spy.lastIfNoneMatch
        XCTAssertEqual(capturedIfNoneMatch, "\"v1\"")
    }

    func testAppArtworkCacheExportsTopShelfJpegThumbnail() throws {
        let exportDir = FileManager.default.temporaryDirectory.appendingPathComponent("dish-topshelf-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: exportDir) }
        let pngBytes = try makeTinyPngData()
        let validName = "\(AppArtworkCache.stableHashKey(pcId: "pc-1", appId: "hades2", kind: .cover)).jpg"
        let exported = AppArtworkCache.exportTopShelfThumbnail(
            from: pngBytes,
            to: exportDir,
            filename: validName,
            maxPixelSize: 320
        )
        XCTAssertTrue(exported)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportDir.appendingPathComponent(validName).path))
    }

    private func makeTinyPngData() throws -> Data {
        let b64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        return try XCTUnwrap(Data(base64Encoded: b64))
    }
}

final class AppArtworkCacheHardeningTests: XCTestCase {

    private final class ClockBox: Sendable {
        private let current: Mutex<Date>

        init(_ start: Date) {
            current = Mutex(start)
        }

        func now() -> Date {
            current.withLock { $0 }
        }

        func advance(by seconds: TimeInterval) {
            current.withLock { $0 = $0.addingTimeInterval(seconds) }
        }
    }

    func testNilEtagExpiresFromL1MemoryAnd304RefreshesDiskMtime() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dish-art-np10-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let b64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let pngBytes = try XCTUnwrap(Data(base64Encoded: b64))
        let clock = ClockBox(Date(timeIntervalSince1970: 1_800_000_000))
        let cache = AppArtworkCache(directory: dir, nilEtagTtlSeconds: 60, now: { clock.now() })
        let spy = ArtworkFetchSpy()

        _ = await cache.image(pcId: "pc-1", appId: "app-1", kind: .cover, etag: nil, maxPixelSize: 128) { etag in
            await spy.record(etag: etag)
            return AppArtworkFetchResult(data: pngBytes, etag: nil, notModified: false)
        }
        let afterFirst = await spy.count
        XCTAssertEqual(afterFirst, 1)

        // Advance past TTL: L1 memory hit must expire and trigger a re-fetch.
        clock.advance(by: 120)
        let refreshed = await cache.image(pcId: "pc-1", appId: "app-1", kind: .cover, etag: nil, maxPixelSize: 128) { etag in
            await spy.record(etag: etag)
            return AppArtworkFetchResult(data: nil, etag: nil, notModified: true)
        }
        XCTAssertNotNil(refreshed)
        let after304 = await spy.count
        XCTAssertEqual(after304, 2, "expired nil-ETag L1 entry must revalidate")

        // 304 must have touched disk mtime so a cold cache inside TTL serves without re-fetching.
        let cold = AppArtworkCache(directory: dir, nilEtagTtlSeconds: 60, now: { clock.now() })
        _ = await cold.image(pcId: "pc-1", appId: "app-1", kind: .cover, etag: nil, maxPixelSize: 128) { etag in
            await spy.record(etag: etag)
            return AppArtworkFetchResult(data: pngBytes, etag: nil, notModified: false)
        }
        let afterCold = await spy.count
        XCTAssertEqual(afterCold, 2, "304 refresh must extend disk TTL")
    }

    func testEvictHostResetsBudgetAndTopShelfExportWritesValidJpegViaImageIO() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dish-art-evict-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let b64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let pngBytes = try XCTUnwrap(Data(base64Encoded: b64))
        let cache = AppArtworkCache(directory: dir, maxDiskEntries: 4, maxDiskBytes: 2048)

        _ = await cache.image(pcId: "pc-a", appId: "g1", kind: .cover, etag: "1", maxPixelSize: 128) { _ in
            AppArtworkFetchResult(data: pngBytes, etag: "1", notModified: false)
        }
        _ = await cache.image(pcId: "pc-b", appId: "g2", kind: .cover, etag: "2", maxPixelSize: 128) { _ in
            AppArtworkFetchResult(data: pngBytes, etag: "2", notModified: false)
        }
        await cache.evictHost(pcId: "pc-a")
        let evictedA = await cache.cachedRawBytes(pcId: "pc-a", appId: "g1", kind: .cover)
        let keptB = await cache.cachedRawBytes(pcId: "pc-b", appId: "g2", kind: .cover)
        XCTAssertNil(evictedA)
        XCTAssertNotNil(keptB)

        let filename = "\(AppArtworkCache.stableHashKey(pcId: "pc-b", appId: "g2", kind: .cover)).jpg"
        XCTAssertTrue(AppArtworkCache.exportTopShelfThumbnail(from: pngBytes, to: dir, filename: filename))
        let jpeg = try Data(contentsOf: dir.appendingPathComponent(filename))
        XCTAssertEqual(Array(jpeg.prefix(3)), [0xFF, 0xD8, 0xFF], "ImageIO export must produce valid JPEG bytes")
    }
}
