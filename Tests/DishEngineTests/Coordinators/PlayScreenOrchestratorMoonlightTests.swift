// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// A picture streamed from a Moonlight host is the active picture: the mode
/// toggle and Close app go to that host, over a scripted host gateway.
@MainActor
final class PlayScreenOrchestratorMoonlightTests: XCTestCase {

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
}
