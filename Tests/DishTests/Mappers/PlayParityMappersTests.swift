// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation
import XCTest
@testable import Dish

/// Verifies Wave 2B mappers for rich `Audio stream` sheet, 14-field Telemetry HUD,
/// Protocol 8 Multi-Stream (`Interactive`/`Gamepad only`/`View only`), Chromecast
/// Destination deduplication & Companion Remote, and `dish://pair-relay?v=1` routing.
final class PlayParityMappersTests: XCTestCase {

    func testAudioStreamSheetSurfacesReclaimActionLocalMuteAndLiveHealth() {
        let facts = AudioStreamFacts(
            pcId: "den",
            hostSupportsSound: true,
            audioOn: .otherDevice,
            audioRoute: .device,
            receivingSound: false,
            locallyMuted: false,
            activeStrategy: "virtual_sink",
            strategyLockedByHost: true,
            hostPeriodMs: 5.0,
            bitrateKbps: 192,
            channels: 6,
            isMoonlight: false
        )
        let state = playAudioStreamSheetState(
            facts: facts,
            settings: .defaults,
            hasLiveOverrides: false,
            canSaveForGame: false
        )
        XCTAssertEqual(state.title, "Audio stream")
        XCTAssertTrue(state.audioOnOtherDevice)
        XCTAssertEqual(state.bringSoundHereTitle, "Bring sound here")
        XCTAssertTrue(state.soundCaptureLocked)
        XCTAssertNotNil(state.soundCaptureLockedNote)

        let health = AudioHealthMetrics(
            isRunning: true,
            isPlaying: true,
            locallyMuted: false,
            channels: 6,
            hardwareOutputChannels: 6,
            bufferedFrames: 480,
            targetDepthFrames: 432,
            underrunFrames: 2,
            overrunFrames: 0,
            hardwareBurstFrames: 256,
            driftRate: 1.0
        )
        let rows = playAudioStreamLiveRows(facts: facts, health: health, locale: Locale(identifier: "en_US_POSIX"))
        XCTAssertEqual(rows.first(where: { $0.id == "status" })?.value, "On another device")
        XCTAssertTrue(rows.first(where: { $0.id == "format" })?.value.contains("192 kbps") == true)
        XCTAssertTrue(rows.first(where: { $0.id == "format" })?.value.contains("5.1") == true)
        XCTAssertEqual(rows.first(where: { $0.id == "underruns" })?.valueColor, DishTheme.warning)
    }

    private func makeSampleTelemetrySnapshot() -> ScreenTelemetrySnapshot {
        ScreenTelemetrySnapshot(
            hot: ScreenTelemetryHotValues(
                captureUs: 1200,
                encodeUs: 2400,
                hostQueueUs: 500,
                networkRttUs: 2000,
                jitterUs: 400,
                clientDecodeUs: 3000,
                clientPipelineUs: 4800,
                framesDropped: 1,
                hdr10Active: true
            ),
            metadata: ScreenTelemetryMetadata(
                codec: "av1",
                strategyActive: "virtual_driver_encode",
                soundStrategyActive: "virtual_sink",
                virtualRefreshHz: 120,
                encoderName: "NVENC",
                streamHdr10: true
            )
        )
    }

    func testFourteenFieldTelemetryHudWithSnapshotRendersAllStages() throws {
        let stats = ScreenStreamStats(
            width: 3840,
            height: 2160,
            fps: 120,
            latencyMs: 11,
            rttMs: 2,
            decodeMs: 3,
            bitsPerSecond: 82_500_000,
            lossPercent: 0.1,
            codec: "AV1",
            hasPicture: true,
            hdr10: true
        )
        let hud = try XCTUnwrap(telemetryHudState(
            stats: stats,
            snapshot: makeSampleTelemetrySnapshot(),
            audioFacts: AudioStreamFacts(bitrateKbps: 256, channels: 8),
            audioState: .soundOn,
            condensed: false,
            locale: Locale(identifier: "en_US_POSIX")
        ))
        let joined = hud.lines.joined(separator: "\n")
        XCTAssertTrue(joined.contains("3840×2160"))
        XCTAssertTrue(joined.contains("HDR10"))
        XCTAssertTrue(joined.contains("Cap 1.2 ms"))
        XCTAssertTrue(joined.contains("Enc 2.4 ms (NVENC)"))
        XCTAssertTrue(joined.contains("Queue 0.5 ms"))
        XCTAssertTrue(joined.contains("Jitter 0.4 ms"))
        XCTAssertTrue(joined.contains("Pres 1.8 ms"))
        XCTAssertTrue(joined.contains("Drop 1"))
        XCTAssertTrue(joined.contains("Opus 256 kbps 7.1"))
    }

    func testMultiStreamMappersUseCanonicalInputPolicyLabels() {
        XCTAssertEqual(inputPolicyLabel(.interactive, pendingApproval: false), "Interactive")
        XCTAssertEqual(inputPolicyLabel(.gamepadOnly, pendingApproval: false), "Gamepad only")
        XCTAssertEqual(inputPolicyLabel(.viewOnly, pendingApproval: false), "View only")
        XCTAssertEqual(inputPolicyLabel(.interactive, pendingApproval: true), "Waiting for approval")
    }

    func testPlayDestinationSheetDeduplicatesNativeDishTvAndSurfacesFirewallWarning() {
        let targets = ScreenTargetsResponse(
            searching: false,
            castBlocked: true,
            targets: [
                CastTargetDto(
                    id: "cast:tv1",
                    name: "Living Room TV",
                    model: "Google TV",
                    kind: "cast",
                    capabilityTier: "android-tv",
                    nativeDish: NativeDishTargetDto(deviceId: "dev-1", name: "Living Room TV", platform: "Android TV")
                ),
                CastTargetDto(id: "cast:tv2", name: "Bedroom Chromecast", model: "Chromecast", kind: "cast")
            ]
        )
        var screenState = ScreenStateResponse()
        screenState.video = ScreenVideoLocationDto(on: "cast", target: "cast:tv2", name: "Bedroom Chromecast", sentBy: "self")
        let pc = PcScreenFact(
            id: "den",
            pcName: "Den PC",
            linkState: .connected,
            soundSupported: true,
            screenGranted: true,
            state: screenState,
            targets: targets
        )
        let dest = playDestinationSheetState(pcs: [pc], pcId: "den")
        XCTAssertEqual(dest.dishTvOptions.count, 1)
        XCTAssertEqual(dest.dishTvOptions[0].advancedWebCastTitle, "Show web Cast for Living Room TV (advanced)")
        XCTAssertEqual(dest.chromecastOptions.count, 1)
        XCTAssertEqual(dest.chromecastOptions[0].title, "Bedroom Chromecast")
        XCTAssertTrue(dest.chromecastOptions[0].selected)
        XCTAssertNotNil(dest.firewallWarning)
        XCTAssertEqual(dest.pullHereTitle, "Pull to this device")

        let remote = castCompanionRemoteState(pcs: [pc], pcId: "den")
        XCTAssertEqual(remote.overlayOptions.map(\.title), ["Off", "Intro", "Always"])
    }

    func testPairRelayUrlParsesCanonicalAndAliasParamsAndRejectsMalformed() throws {
        let canonical = try XCTUnwrap(URL(string: "dish://pair-relay?v=1&host=192.168.1.40&name=Den%20PC&pin=4821&protocol=satellite"))
        XCTAssertEqual(
            parseDishURL(canonical),
            .pairRelay(PairRelayPayload(version: 1, hostAddress: "192.168.1.40", pcName: "Den PC", pin: "4821", transport: .satellite))
        )

        let aliases = try XCTUnwrap(URL(string: "dish://pair-relay?pc=Living%20PC&code=123456"))
        XCTAssertEqual(
            parseDishURL(aliases),
            .pairRelay(PairRelayPayload(version: 1, hostAddress: "", pcName: "Living PC", pin: "123456", transport: .satellite))
        )

        for bad in [
            "dish://pair-relay?v=2&pc=Den&pin=4821",
            "dish://pair-relay?pc=Den&pin=abcd",
            "dish://pair-relay?pc=Den&pin=123456789",
            "dish://pair-relay?pin=4821"
        ] {
            let url = try XCTUnwrap(URL(string: bad))
            XCTAssertNil(parseDishURL(url), "Must reject malformed pair-relay URL: \(bad)")
        }

        // Non-mutating plan only opens the confirmation sheet.
        let payload = PairRelayPayload(hostAddress: "192.168.1.40", pcName: "Den PC", pin: "4821")
        let plan = dishURLPlan(.pairRelay(payload), canScan: true)
        XCTAssertEqual(plan.events, [.wake, .closePlay, .select(.connections), .openSheet(.pairRelay(payload))])
        XCTAssertFalse(plan.startScan)
    }

    func testArtworkCacheEvictHostIsolatesHostsWhileKeepingTopShelfHashPureHex() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dish-evict-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = AppArtworkCache(directory: dir)
        let pngB64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let png = try XCTUnwrap(Data(base64Encoded: pngB64))

        let topShelfFilename = "\(AppArtworkCache.stableHashKey(pcId: "pc-a", appId: "hades2", kind: .cover)).jpg"
        XCTAssertTrue(AppArtworkValidation.isValidTopShelfFilename(topShelfFilename))

        _ = await cache.image(pcId: "pc-a", appId: "hades2", kind: .cover, etag: "\"v1\"", maxPixelSize: 128) { _ in
            AppArtworkFetchResult(data: png, etag: "\"v1\"", notModified: false)
        }
        _ = await cache.image(pcId: "pc-b", appId: "hades2", kind: .cover, etag: "\"v1\"", maxPixelSize: 128) { _ in
            AppArtworkFetchResult(data: png, etag: "\"v1\"", notModified: false)
        }

        await cache.evictHost(pcId: "pc-a")
        let pcABytes = await cache.cachedRawBytes(pcId: "pc-a", appId: "hades2", kind: .cover)
        let pcBBytes = await cache.cachedRawBytes(pcId: "pc-b", appId: "hades2", kind: .cover)
        XCTAssertNil(pcABytes, "evictHost must delete all artwork cached for forgotten PC")
        XCTAssertNotNil(pcBBytes, "evictHost must never touch artwork for other PCs")
    }
}
