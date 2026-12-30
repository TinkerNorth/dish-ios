// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Regression tests covering D-103/D-104 adversarial audit P1 fixes:
/// - Sparse tier promotion re-diff (`Save for this PC` / `Save for this game`)
/// - Moonlight video stream `activePictureStreamPcId` routing for mode toggle,
///   desktop input, and close app.
@MainActor
final class D103D104AuditRegressionTests: XCTestCase {

    func testSparseTierPromotionReDiffsAgainstParentAndClearsConflictingPerGameOverrides() throws {
        let fixture = try SatelliteModelFixture(self)
        let model = fixture.container
        let pcId = "pc-promo"
        let appId = "hades2"

        model.settingsStore.updateGlobalStreamSettings {
            $0.frameRate = .fps60
            $0.hdr = .auto
        }
        model.settingsStore.updateQuickSettings(for: pcId) {
            $0.frameRate = .fps120
        }
        model.settingsStore.updatePerGameSparseSettings(for: pcId, appId: appId) {
            $0.hdr = .on
            $0.codec = .hevc
        }

        // Simulate an active Moonlight video stream on `pcId` running `appId`.
        model.network.moonlight.activeVideoHostId = pcId
        model.network.moonlight.activeVideoAppId = appId
        model.network.moonlight.activeVideoAppName = "Hades II"

        // Live edits: revert frameRate back to Global's 60 Hz, and flip hdr to .off.
        model.playStore.performQuickSettings(.update {
            $0.frameRate = .fps60
            $0.hdr = .off
        })
        XCTAssertTrue(model.hasActiveLiveSessionOverrides(for: pcId))

        // Save for this PC:
        // 1) Tier 2 Per-PC must NOT store redundant frameRate == .fps60 (matches Global!).
        // 2) Tier 2 Per-PC MUST store hdr == .off.
        // 3) Tier 3 Per-Game MUST clear conflicting `hdr` override while keeping untouched `codec == .hevc`.
        model.playStore.performQuickSettings(.saveVideoForCurrentPc)
        XCTAssertFalse(model.hasActiveLiveSessionOverrides(for: pcId))
        XCTAssertNil(model.perPcSparseSettings(for: pcId).frameRate, "Matching Global value must not pollute Tier 2 Per-PC")
        XCTAssertEqual(model.perPcSparseSettings(for: pcId).hdr, .off)
        XCTAssertNil(model.settingsStore.perGameSparseSettings(for: pcId, appId: appId).hdr, "Conflicting Per-Game hdr must be cleared")
        XCTAssertEqual(model.settingsStore.perGameSparseSettings(for: pcId, appId: appId).codec, .hevc)
        XCTAssertEqual(
            model.settingsStore.resolvedStreamSettings(for: pcId, appId: appId).hdr,
            .off,
            "Active stream must not snap back to stale Per-Game HDR"
        )

        // Now live-edit `codec` back to inherited `.auto` and Save for this game:
        // Tier 3 Per-Game must re-diff cleanly to empty instead of storing redundant `.auto`.
        model.playStore.performQuickSettings(.update { $0.codec = .auto })
        model.playStore.performQuickSettings(.saveVideoForCurrentGame)
        XCTAssertNil(model.settingsStore.perGameSparseSettings(for: pcId, appId: appId).codec)
        XCTAssertTrue(model.settingsStore.perGameSparseSettings(for: pcId, appId: appId).isEmpty)
    }

    func testMoonlightVideoStreamUsesActivePictureStreamPcIdForModeToggleAndCloseApp() async throws {
        let (model, moonlight, gateway, hostId) = try makeMoonlightVideoModel()

        moonlight.startVideoStream(hostId: hostId, appId: "42")
        await moonlight.awaitQuiet()
        XCTAssertEqual(model.activePictureStreamPcId, hostId)
        XCTAssertNil(model.screen.activePicturePcId)
        XCTAssertTrue(model.playStore.pictureHoldingScreenAwake)

        XCTAssertEqual(model.sessionInputMode(for: hostId), .game)
        model.playStore.performDesktopInput(.toggleSessionInputMode)
        XCTAssertEqual(model.sessionInputMode(for: hostId), .desktop)
        model.playStore.performDesktopInput(.toggleSessionInputMode)
        XCTAssertEqual(model.sessionInputMode(for: hostId), .game)

        model.playStore.closeActivePictureApp("42")
        await moonlight.awaitQuiet()
        XCTAssertEqual(gateway.count(.secure, "/cancel"), 1)
        XCTAssertNil(moonlight.activeVideoHostId)
    }

    private func makeMoonlightVideoModel() throws -> (
        model: AppContainer,
        moonlight: MoonlightConnectionManager,
        gateway: ScriptedMoonlightGateway,
        hostId: String
    ) {
        let defaults = try TestDefaults.fresh(self)
        let host = MoonlightHost(name: "Living Room PC", address: "10.0.0.9", uniqueId: "abc")
        let store = MoonlightHostStore(defaults: defaults)
        var remembered = RememberedMoonlightHost(host: host, paired: true)
        remembered.uniqueId = "abc"
        remembered.lastAppId = "42"
        remembered.lastAppName = "Hades II"
        store.put(remembered)

        let gateway = Self.gatewayOfAHostRunningHades()
        let edges = FakeMoonlightEdges()
        edges.ports = MoonlightStreamPorts(controlPort: 47999, videoPort: 47998, audioPort: 48000, connectData: 1, pingPayload: "")
        let moonlight = MoonlightConnectionManager(
            store: store,
            gateway: gateway,
            identity: nil,
            edges: edges,
            discover: { [] },
            random: { Data(repeating: 0x42, count: $0) },
            nonce: { "n" }
        )
        moonlight.enableVideoAudioHardware = false
        let network = TestNetwork.stack(defaults: defaults, moonlight: moonlight)
        let model = AppContainer(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            streamSettings: StreamSettingsStores(defaults: defaults),
            padArrange: PadArrangeStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: RecordedLocalNetworkAccess(),
            pads: ControllerStack(source: FakeControllerSource(slots: []), defaults: defaults),
            network: network,
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults),
            seams: AppContainerSeams(lowPowerTicker: ManualTicker())
        )
        return (model, moonlight, gateway, host.id)
    }

    private static func gatewayOfAHostRunningHades() -> ScriptedMoonlightGateway {
        let gateway = ScriptedMoonlightGateway()
        let appXml = "<root status_code=\"200\"><App><AppTitle>Hades II</AppTitle><ID>42</ID></App></root>"
        gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
        gateway.answerSecure("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
        gateway.answerSecure("/applist", .init(status: 200, body: appXml))
        gateway.answerSecure("/launch", .init(status: 200, body: MoonlightManagerTestCase.launchOk))
        gateway.answerSecure("/cancel", .init(status: 200, body: MoonlightManagerTestCase.cancelled))
        return gateway
    }

    func testScreenGrantStoreNeverPersistsHiddenApps() throws {
        let defaults = try TestDefaults.fresh(self)
        let store = ScreenGrantStore(defaults: defaults)
        store.recordApps([
            ScreenAppDto(id: "desktop", kind: "desktop", name: "Desktop", hidden: false),
            ScreenAppDto(id: "secret", kind: "game", name: "Hidden Tool", hidden: true),
            ScreenAppDto(id: "hades2", kind: "game", name: "Hades II", hidden: false)
        ], for: "pc-1")

        XCTAssertEqual(store.rememberedApps(for: "pc-1").map(\.id), ["desktop", "hades2"])
        let reloaded = ScreenGrantStore(defaults: defaults)
        XCTAssertEqual(reloaded.rememberedApps(for: "pc-1").map(\.id), ["desktop", "hades2"])
    }

    nonisolated func testScreenStreamVideoDtoDecodesChromaAndMediaClientDetectsChromaChange() throws {
        let json = """
        {"codec":"hevc","width":1920,"height":1080,"fps":60,"hdr":"sdr","chroma":"444"}
        """
        let dto = try JSONDecoder().decode(ScreenStreamVideoDto.self, from: Data(json.utf8))
        XCTAssertEqual(dto.chroma, "444")
        XCTAssertTrue(dto.isChroma444)

        let key = Data(repeating: 0x33, count: 32)
        let client = try XCTUnwrap(ScreenMediaClient(pairingKey: key))
        defer { client.stop() }
        let saltHex = String(repeating: "11", count: 16)
        let stream420 = ScreenStreamDto(
            id: 7,
            port: 9880,
            salt: saltHex,
            viewerTag: client.expectedViewerTag,
            aead: MediaAead.chacha20Poly1305.rawValue,
            video: ScreenStreamVideoDto(codec: "hevc", width: 1920, height: 1080, fps: 60, chroma: "420")
        )
        XCTAssertTrue(client.openStream(
            hostIP: "127.0.0.1",
            stream: stream420,
            videoEnabled: true,
            audioEnabled: false,
            enableAudioHardware: false,
            customVideoSink: { _ in nil }
        ))
        let stream444 = ScreenStreamDto(
            id: 7,
            port: 9880,
            salt: saltHex,
            viewerTag: client.expectedViewerTag,
            aead: MediaAead.chacha20Poly1305.rawValue,
            video: ScreenStreamVideoDto(codec: "hevc", width: 1920, height: 1080, fps: 60, chroma: "444")
        )
        XCTAssertTrue(client.updateMedia(stream: stream444, videoEnabled: true, audioEnabled: false, enableAudioHardware: false))
        let postedChroma = client.lifecycle.withLock(\.activeChroma)
        XCTAssertEqual(postedChroma, "444")
    }
}
