// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// The Moonlight hosts as the pages manage them, by the coordinator alone:
/// remembered hosts that say nothing, and the manager's reports made by hand.
@MainActor
final class MoonlightHostCoordinatorTests: XCTestCase {

    @MainActor
    private final class Rig {
        let network: NetworkStack
        let screen = ScreenSessionManager.quiet()
        let pads: ControllerStack
        let pairing: PairingCoordinator
        let routes: PadRoutingCoordinator
        let hosts: MoonlightHostCoordinator
        let den = MoonlightHost(name: "Den", address: "10.0.0.9", httpPort: 47989)
        var publications = 0

        init(defaults: UserDefaults) {
            network = TestNetwork.stack(defaults: defaults)
            pads = ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad]), defaults: defaults)
            pairing = PairingCoordinator(network: network, device: DevicePreferenceStore(defaults: defaults))
            routes = PadRoutingCoordinator(pads: pads, network: network)
            hosts = MoonlightHostCoordinator(network: network, screen: screen, pairing: pairing, routes: routes)
            routes.wire { hooks in
                hooks.onSyncDiscovery = { [weak self] in self?.publications += 1 }
            }
            network.moonlight.rememberPaired(den, paired: true, answeredUniqueId: "uid-den")
        }
    }

    private func makeRig() throws -> Rig {
        try Rig(defaults: TestDefaults.fresh(self))
    }

    func testTheFactsListTheHostsWithTheAppPickedForEach() throws {
        let rig = try makeRig()
        rig.hosts.setApp(rig.den.id, appId: "42", appName: "Hades II")

        let facts = rig.hosts.facts

        XCTAssertEqual(facts.hosts.map(\.id), [rig.den.id])
        XCTAssertEqual(facts.pickedApps, [rig.den.id: "42"])
        XCTAssertFalse(facts.scanning)
        XCTAssertNil(facts.pin)
        XCTAssertNil(facts.lastEvent)
    }

    func testWhatTheManagerReportsReachesTheFactsAndThePairingCard() throws {
        let rig = try makeRig()
        rig.hosts.wireMoonlight()
        rig.pairing.beginPairing(serverId: rig.den.id)

        rig.network.moonlight.onEvent?(.pairingPinReady(host: rig.den, pin: "1234"))

        XCTAssertEqual(rig.hosts.lastEvent, .pairingPinReady(host: rig.den, pin: "1234"))
        XCTAssertEqual(rig.hosts.facts.pin, MoonlightPinPrompt(host: rig.den, pin: "1234"))
        XCTAssertEqual(rig.pairing.openMoonlightPairing?.pin, "1234")

        rig.network.moonlight.onEvent?(.endedByHost(rig.den))
        XCTAssertEqual(rig.hosts.facts.lastEvent, .endedByHost(rig.den), "every event is the last one, a pairing's or not")
    }

    func testThePoolsChangesAndTheStreamsQuestionsGoToWhoeverIsWired() throws {
        let rig = try makeRig()
        var poolChanges = 0
        var cleared: [String] = []
        rig.hosts.wire { hooks in
            hooks.onPoolChanged = { poolChanges += 1 }
            hooks.onResolveLaunch = { hostId, appId in
                (MoonlightStreamConfig(), hostId == rig.den.id, appId == "42")
            }
            hooks.onClearLiveSessionOverrides = { cleared.append($0) }
        }
        rig.hosts.wireMoonlight()

        rig.network.moonlight.onPoolChanged?()
        XCTAssertEqual(poolChanges, 1)

        let resolved = try XCTUnwrap(rig.network.moonlight.resolveStreamConfig?(rig.den.id, "42"))
        XCTAssertTrue(resolved.1)
        XCTAssertTrue(resolved.2)

        rig.network.moonlight.onVideoSurfaceEvent?(true, rig.den.id)
        XCTAssertEqual(rig.screen.pendingUiEvent?.event, .openPictureSurface(pcId: rig.den.id))
        XCTAssertEqual(cleared, [], "an opening picture keeps what the session changed")
        try rig.screen.consumeUiEvent(XCTUnwrap(rig.screen.pendingUiEvent?.id))

        rig.network.moonlight.onVideoSurfaceEvent?(false, rig.den.id)
        XCTAssertEqual(rig.screen.pendingUiEvent?.event, .closePictureSurface(pcId: rig.den.id))
        XCTAssertEqual(cleared, [rig.den.id])
    }

    func testAStreamAskedAboutBeforeAnybodyIsWiredGetsThePlainSettings() throws {
        let rig = try makeRig()
        rig.hosts.wireMoonlight()

        let resolved = try XCTUnwrap(rig.network.moonlight.resolveStreamConfig?(rig.den.id, "42"))

        XCTAssertFalse(resolved.1)
        XCTAssertFalse(resolved.2)
    }

    func testForgettingAHostLetsItsPadsGoTellsWhoKeepsItsSettingsAndPublishesTheRoutes() async throws {
        let rig = try makeRig()
        let pad = SatelliteModelFixture.pad
        var forgotten: [String] = []
        rig.hosts.wire { $0.onForgetHost = { forgotten.append($0) } }
        XCTAssertTrue(rig.network.hub.bind(slotId: pad.id, connectionId: rig.den.id, capabilities: pad.capabilities, emulateAs: .dualSense))

        rig.hosts.forget(rig.den.id)

        XCTAssertEqual(forgotten, [rig.den.id])
        XCTAssertNil(rig.network.hub.bindings[pad.id])
        XCTAssertEqual(rig.publications, 1)
        await rig.network.moonlight.awaitQuiet()
        XCTAssertNil(rig.network.moonlight.rememberedHost(id: rig.den.id))
        XCTAssertEqual(rig.hosts.facts.hosts, [])
    }

    func testPickingAnAppRemembersItForItsHost() throws {
        let rig = try makeRig()

        rig.hosts.pickApp(rig.den.id, appId: "42")

        XCTAssertEqual(rig.network.moonlight.rememberedHost(id: rig.den.id)?.lastAppId, "42")
        XCTAssertEqual(rig.hosts.facts.pickedApps[rig.den.id], "42")
    }

    func testARowsPairActionOpensNoCardAndItsOtherActionsLeaveTheHostRemembered() throws {
        let rig = try makeRig()

        for action in [MoonlightRowAction.pair, .rePair, .disconnect, .reconnect, .startSession, .retry, .quitApp] {
            rig.hosts.perform(action, hostId: rig.den.id)
        }
        rig.hosts.disconnect(rig.den.id)

        XCTAssertNil(rig.pairing.moonlightPairingTargetId, "a row pairs in place; the card is the sheet's")
        XCTAssertNotNil(rig.network.moonlight.rememberedHost(id: rig.den.id))
    }
}
