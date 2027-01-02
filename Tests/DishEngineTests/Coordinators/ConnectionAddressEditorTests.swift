// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// A saved connection's address, offered and edited by the editor alone:
/// remembered PCs with no socket behind them and a pasteboard that records.
@MainActor
final class ConnectionAddressEditorTests: XCTestCase {

    @MainActor
    private final class Rig {
        let pads: ControllerStack
        let network: NetworkStack
        let connections: ConnectionsCoordinator
        let routes: PadRoutingCoordinator
        let pasteboard = RecordedPasteboard()
        let editor: ConnectionAddressEditor
        var publications = 0

        init(defaults: UserDefaults) {
            pads = ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad]), defaults: defaults)
            network = TestNetwork.stack(defaults: defaults)
            let onboarding = OnboardingPreferenceStore(defaults: defaults)
            connections = ConnectionsCoordinator(network: network, onboarding: onboarding, screen: .quiet())
            routes = PadRoutingCoordinator(pads: pads, network: network)
            editor = ConnectionAddressEditor(
                network: network,
                pads: pads,
                connections: connections,
                routes: routes,
                pasteboard: pasteboard
            )
            routes.wire { hooks in
                hooks.onSyncDiscovery = { [weak self] in self?.publications += 1 }
            }
        }

        func remember(_ server: DiscoveredServer) {
            network.wifi.store.remember(server)
            network.wifi.refreshRemembered()
        }
    }

    private func makeRig() throws -> Rig {
        try Rig(defaults: TestDefaults.fresh(self))
    }

    func testAnAddressIsOfferedWithoutThePortsThatAreTheDefaults() throws {
        let rig = try makeRig()
        let plain = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        let custom = DiscoveredServer(name: "Office PC", ip: "fe80::1", udpPort: 9900, httpPort: 9555, machineId: "office-1")
        rig.remember(plain)
        rig.remember(custom)

        XCTAssertEqual(rig.editor.info(id: plain.id), ConnectionAddressInfo(kind: .satellite, address: "192.168.1.24", udpPort: ""))
        XCTAssertEqual(rig.editor.info(id: custom.id), ConnectionAddressInfo(kind: .satellite, address: "[fe80::1]:9555", udpPort: "9900"))
        XCTAssertNil(rig.editor.info(id: "nobody"))
    }

    func testCopyingPutsTheOfferedAddressOnThePasteboard() throws {
        let rig = try makeRig()
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", httpPort: 9555, machineId: "den-1")
        rig.remember(den)

        rig.editor.copyAddress(of: den.id)
        rig.editor.copyAddress(of: "nobody")

        XCTAssertEqual(rig.pasteboard.copies, ["192.168.1.24:9555"])
    }

    func testAnEditClearsThePCsNoticeAndPublishesTheRoutes() throws {
        let rig = try makeRig()
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        rig.remember(den)
        rig.connections.recordNotice(.noSharedKey, for: den.id)

        let edited = rig.editor.update(id: den.id, address: "192.168.1.99:9555", udpPort: "9900")

        XCTAssertEqual(edited, den.id, "a satellite keeps the id its machine gave it")
        XCTAssertEqual(rig.editor.info(id: den.id), ConnectionAddressInfo(kind: .satellite, address: "192.168.1.99:9555", udpPort: "9900"))
        XCTAssertNil(rig.connections.attemptNotices.state[den.id], "the old address's failure says nothing about the new one")
        XCTAssertEqual(rig.publications, 1)
    }

    func testAnAddressThatCannotBeReadChangesNothing() throws {
        let rig = try makeRig()
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        rig.remember(den)

        XCTAssertNil(rig.editor.update(id: den.id, address: "fd00::1"), "a bare IPv6 literal needs its brackets")
        XCTAssertNil(rig.editor.update(id: den.id, address: "192.168.1.24", udpPort: "port"))
        XCTAssertNil(rig.editor.update(id: "nobody", address: "192.168.1.30"))
        XCTAssertNil(rig.editor.update(id: MoonlightHostStore.hostId(address: "10.0.0.1"), address: "   "))

        XCTAssertEqual(rig.editor.info(id: den.id)?.address, "192.168.1.24")
        XCTAssertEqual(rig.publications, 0)
    }

    func testAMoonlightHostThatMovesTakesItsBindingAndItsRememberedPadAlong() throws {
        let rig = try makeRig()
        let pad = SatelliteModelFixture.pad
        let host = MoonlightHost(name: "Apollo", address: "192.168.1.40", httpPort: 47989)
        rig.network.moonlight.rememberPaired(host, paired: true, answeredUniqueId: "uid-a")
        XCTAssertTrue(rig.network.hub.bind(slotId: pad.id, connectionId: host.id, capabilities: pad.capabilities, emulateAs: .dualSense))
        rig.pads.perPcEmulation.remember(.xboxWireless, slotId: pad.id, connectionId: host.id)
        rig.connections.recordNotice(.noSharedKey, for: host.id)
        XCTAssertEqual(rig.editor.info(id: host.id), ConnectionAddressInfo(kind: .moonlight, address: "192.168.1.40", udpPort: ""))

        let moved = try XCTUnwrap(rig.editor.update(id: host.id, address: " 192.168.1.99:48000 "))

        XCTAssertEqual(moved, MoonlightHostStore.hostId(address: "192.168.1.99"))
        XCTAssertEqual(rig.network.hub.bindings[pad.id], moved)
        XCTAssertEqual(rig.pads.perPcEmulation.remembered(slotId: pad.id, connectionId: moved), .xboxWireless)
        XCTAssertNil(rig.pads.perPcEmulation.remembered(slotId: pad.id, connectionId: host.id))
        XCTAssertNil(rig.connections.attemptNotices.state[host.id])
        XCTAssertEqual(rig.editor.info(id: moved), ConnectionAddressInfo(kind: .moonlight, address: "192.168.1.99:48000", udpPort: ""))
        XCTAssertEqual(rig.publications, 1)
    }
}
