// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Narrow-fake suite for `PlayScreenOrchestrator`: play requests, multi-stream
/// join checks, telemetry/frame accessors, default play screen selection, and
/// `PlayScreenIntent` / `MultiStreamIntent` dispatch.
@MainActor
final class PlayScreenOrchestratorTests: XCTestCase {

    private struct Rig {
        let orchestrator: PlayScreenOrchestrator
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
        let audio = PlayAudioCoordinator(network: network, screen: screen, playOverlay: overlay)
        let modes = PlayControlModeCoordinator(pads: pads, hub: network.hub, padArrange: PadArrangeStore(defaults: defaults))
        let orchestrator = PlayScreenOrchestrator(
            dependencies: PlayScreenOrchestrator.Dependencies(
                network: network,
                screen: screen,
                playOverlay: overlay,
                streaming: streaming,
                streamSettings: streamSettings,
                library: library,
                desktopInput: desktop
            ),
            audio: audio,
            controlModes: modes
        )
        return Rig(orchestrator: orchestrator, gateway: gateway, network: network, screen: screen, overlay: overlay)
    }

    func testAccessorsDefaultScreenAndLeaveHook() throws {
        let rig = try makeRig()
        var closed = 0
        rig.orchestrator.wire(readAttemptNotice: { _ in nil }, onClosePlay: { closed += 1 })

        XCTAssertFalse(rig.orchestrator.hasActivePictureStream)
        XCTAssertFalse(rig.orchestrator.pictureHoldingScreenAwake)
        XCTAssertNil(rig.orchestrator.activePictureFrameSource())
        XCTAssertNil(rig.orchestrator.takeLatestDecodedPictureFrame())
        XCTAssertNil(rig.orchestrator.activePictureDisplayFormat())
        XCTAssertEqual(rig.orchestrator.homePlayCardsFacts.pcs, [])
        XCTAssertEqual(rig.orchestrator.activePictureFacts.pcId, nil)
        XCTAssertEqual(rig.orchestrator.playOverlayFacts.isOverlayVisible, false)
        XCTAssertEqual(rig.orchestrator.multiStreamFacts(for: "mid:den").enabled, false)
        XCTAssertEqual(rig.orchestrator.livePictureTelemetry(for: "mid:den").fps, 0)
        XCTAssertEqual(rig.orchestrator.screenTelemetrySnapshot(for: "mid:den").fps, 0)
        XCTAssertEqual(rig.orchestrator.audioStreamHealth(for: "mid:den").isRunning, false)

        let pc = rig.network.poolSatellite("den")
        XCTAssertEqual(rig.orchestrator.defaultPlayScreenForPicture(on: pc.id), .picture)
        XCTAssertTrue(rig.network.hub.bind(slotId: onScreenSlotId, connectionId: pc.id, capabilities: .none, emulateAs: .xboxWireless))
        XCTAssertEqual(rig.orchestrator.defaultPlayScreenForPicture(on: pc.id), .gamepad)

        rig.orchestrator.leavePlayCover()
        XCTAssertEqual(closed, 1, "leaving with no active picture calls onClosePlay")
        rig.orchestrator.closePicturePlay()
        rig.orchestrator.updatePictureViewportTransform(zoom: 1.5, panX: 0, panY: 0)
    }

    func testRequestPlayAndIntentDispatchCoverAllPlayAndMultiStreamArms() throws {
        let rig = try makeRig()
        let pc = rig.network.poolSatellite("den")
        XCTAssertFalse(rig.orchestrator.needsMultiStreamJoinChoice(on: pc.id))
        XCTAssertEqual(rig.orchestrator.requestPlay(appId: "elden", on: pc.id), .started)
        XCTAssertEqual(rig.orchestrator.requestPlay(appId: nil, on: pc.id), .started)

        rig.orchestrator.pressPlayAppTile(appId: "elden", on: pc.id, cardStaysInView: false)
        rig.orchestrator.showScreenHere(on: pc.id)
        rig.orchestrator.stopScreenStreaming(on: pc.id)
        rig.orchestrator.closeScreenApp("elden", on: pc.id)
        rig.orchestrator.forceCloseScreenApp("elden", on: pc.id)
        rig.orchestrator.closeActivePictureApp("elden")
        rig.orchestrator.forceCloseActivePictureApp("elden")
        rig.orchestrator.switchActivePictureApp("hades")
        rig.orchestrator.joinMultiStream(mode: .ownVirtualScreen, appId: nil, on: pc.id)
        rig.orchestrator.refreshHostDisplays(for: pc.id)
        rig.orchestrator.refreshStreamsRoster(for: pc.id)

        for intent: PlayScreenIntent in [
            .setVideoTarget("self"), .setSoundHere(true), .setSoundOff, .setSoundWithPicture,
            .stopStreaming, .closeApp("elden"), .forceCloseApp("elden"),
            .startTargetsPolling, .stopTargetsPolling, .setLocalAudioMuted(true),
            .setAudioRoute(.off), .setAudioSource(.appProcess), .setCastOverlayMode(.intro)
        ] {
            rig.orchestrator.perform(intent, on: pc.id)
        }
        for intent: MultiStreamIntent in [
            .clearMultiStreamConflict, .joinMultiStream(mode: .ownVirtualScreen, appId: nil),
            .switchMultiStreamDisplay("d0"), .updateStreamInputPolicy(.viewOnly, streamId: "s0"),
            .stopPeerStream("s0"), .setRosterPanicMute(true), .refreshHostDisplays, .refreshStreamsRoster
        ] {
            rig.orchestrator.perform(intent, on: pc.id)
        }
    }
}
