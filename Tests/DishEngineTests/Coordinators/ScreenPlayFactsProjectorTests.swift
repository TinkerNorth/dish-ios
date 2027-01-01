// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Narrow-fake suite for `ScreenPlayFactsProjector`: home cards, active
/// picture facts, play overlay facts, and multi-stream facts for both
/// Satellite and Moonlight hosts.
@MainActor
final class ScreenPlayFactsProjectorTests: XCTestCase {

    private struct Rig {
        let projector: ScreenPlayFactsProjector
        let gateway: FakeScreenRestGateway
        let network: NetworkStack
        let screen: ScreenSessionManager
        let overlay: PlayOverlayController
    }

    private func makeRig() throws -> Rig {
        let defaults = try TestDefaults.fresh(self)
        let pads = ControllerStack(source: FakeControllerSource(), defaults: defaults)
        let network = TestNetwork.stack(defaults: defaults)
        let gateway = FakeScreenRestGateway()
        let screen = ScreenSessionManager.quiet(gateway: gateway)
        let overlay = PlayOverlayController(ticker: ManualTicker())
        let streaming = StreamingPreferenceStore(defaults: defaults)
        let streamSettings = StreamSettingsCoordinator(
            layers: StreamSettingsLayers(stores: StreamSettingsStores(defaults: defaults)),
            screen: screen,
            network: network,
            hardwareCaps: FakeHardwareCaps(codecs: ["h264"], chroma444: false),
            audioOutput: FakeAudioOutput(channels: 2, deviceName: ""),
            debounceTicker: ManualTicker()
        )
        let library = GameLibraryCoordinator(screen: screen, network: network)
        let desktop = PlayDesktopInputCoordinator(pads: pads, network: network, screen: screen, playOverlay: overlay)
        let projector = ScreenPlayFactsProjector(
            network: network,
            screen: screen,
            playOverlay: overlay,
            streaming: streaming,
            streamSettings: streamSettings,
            library: library,
            desktopInput: desktop,
            isLocalAudioMuted: { _ in false },
            readAttemptNotice: { _ in nil }
        )
        return Rig(projector: projector, gateway: gateway, network: network, screen: screen, overlay: overlay)
    }

    func testProjectsSatelliteHomeCardsAndMultiStreamFacts() async throws {
        let rig = try makeRig()
        let pc = rig.network.poolSatellite("den")
        var state = ScreenStateResponse()
        state.httpStatus = 200
        state.reachable = true
        state.multiStream = MultiStreamMetaDto(enabled: true, maxConcurrentStreams: 4, activeStreamCount: 2)
        rig.gateway.fetchScreenResponse = state
        _ = await rig.screen.refreshScreenState(for: pc.id)

        let cards = rig.projector.homePlayCardsFacts
        XCTAssertEqual(cards.pcs.map(\.id), [pc.id])
        XCTAssertEqual(rig.projector.multiStreamFacts(for: pc.id).enabled, true)
        XCTAssertEqual(rig.projector.multiStreamFacts(for: pc.id).activeStreams, 2)
        XCTAssertEqual(rig.projector.activePictureFacts.isSatellite, true)
        XCTAssertEqual(rig.projector.playOverlayFacts.isOverlayVisible, false)
    }

    func testProjectsMoonlightActivePictureAndOverlayFacts() throws {
        let rig = try makeRig()
        let host = MoonlightHost(name: "Couch PC", address: "10.0.0.9", uniqueId: "ml-couch")
        var record = RememberedMoonlightHost(host: host, paired: true)
        record.cachedApps = [RememberedMoonlightApp(id: "42", title: "Desktop", hdrSupported: false)]
        rig.network.moonlight.store.put(record)
        rig.network.moonlight.publishRemembered()
        rig.network.moonlight.activeVideoHostId = host.id
        rig.network.moonlight.activeVideoAppId = "42"
        rig.network.moonlight.activeVideoAppName = "Desktop"

        let active = rig.projector.activePictureFacts
        XCTAssertEqual(active.pcId, host.id)
        XCTAssertEqual(active.pcName, "Couch PC")
        XCTAssertFalse(active.isSatellite)
        XCTAssertTrue(active.appIsDesktop)

        let overlay = rig.projector.playOverlayFacts
        XCTAssertTrue(overlay.soundSupported)
        XCTAssertTrue(overlay.soundHere)
        XCTAssertEqual(overlay.apps.map(\.id), ["42"])
    }
}
