// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

/// D-49 3-group context menu and Forget confirmation dialog tests for PC cards.
final class ConnectionsContextMenuMappersTests: XCTestCase {

    func testAnOnlinePairedRowOffersOpenDisconnectAndForgetWithoutAlwaysShownRepair() {
        let row = connectionRow(
            ConnectionsFixture.pc("Living Room PC", state: .online(latencyMs: 4, controllers: 1)),
            now: FactsFixture.now,
            paired: true
        )
        XCTAssertEqual(row.actions, ConnectionItems.paired([ConnectionItems.disconnect("Living Room PC")], "Living Room PC"))
    }

    func testAnOnlineSatelliteV5WithMouseControlOffersOpenMouseInGroupTwo() {
        let v5Ready = ConnectionFact(
            id: "lr",
            name: "Living Room PC",
            address: "192.168.1.40",
            kind: .satellite,
            state: .online(latencyMs: 3, controllers: 0),
            protocolVersion: 5,
            mouseControlGranted: true
        )
        let row = connectionRow(v5Ready, now: FactsFixture.now, paired: true)
        XCTAssertEqual(
            row.actions,
            ConnectionItems.paired([ConnectionItems.openMouse("lr"), ConnectionItems.disconnect("lr")], "lr")
        )
    }

    func testARestingPairedRowOffersOpenConnectAndForget() {
        let row = connectionRow(ConnectionsFixture.pc("Office PC", state: .offline(lastSeen: nil)), now: FactsFixture.now, paired: true)
        XCTAssertEqual(row.actions, ConnectionItems.paired([ConnectionItems.connect("Office PC")], "Office PC"))
    }

    /// A paired PC that revoked its key offers Re-pair in Group 2.
    func testARevokedPairedRowOffersOpenRepairAndForget() {
        let row = connectionRow(ConnectionsFixture.pc("Den PC", state: .needsPairing), now: FactsFixture.now, paired: true)
        XCTAssertEqual(row.actions, ConnectionItems.paired([ConnectionItems.repair("Den PC")], "Den PC"))
    }

    /// Forget This PC asks first, in the words of the PC's page: what goes,
    /// and how many controllers stop streaming. A found PC has nothing to forget.
    func testAPairedRowsForgetAsksFirstAndNamesWhatStops() {
        let bound = ConnectionFact(
            id: "lr",
            name: "Living Room PC",
            address: "192.168.1.24",
            kind: .satellite,
            state: .online(latencyMs: 4, controllers: 2),
            boundControllerIds: ["pad", "on-screen"]
        )
        let row = connectionRow(bound, now: FactsFixture.now, paired: true)
        XCTAssertEqual(row.forget, ForgetPcState(
            button: "Forget This PC",
            title: "Forget This PC",
            message: "Its pairing key is deleted. 2 controllers stop streaming, and you’ll need the PIN again.",
            confirm: "Forget",
            cancel: "Cancel"
        ))
        let resting = connectionRow(ConnectionsFixture.pc("Office PC", state: .offline(lastSeen: nil)), now: FactsFixture.now, paired: true)
        XCTAssertEqual(resting.forget?.message, "Its pairing key is deleted. You’ll need the PIN again.")
        XCTAssertNil(connectionRow(ConnectionsFixture.pc("Den PC", state: .needsPairing), now: FactsFixture.now).forget)
    }
}

final class ConnectionsUnifiedSectionMappersTests: XCTestCase {

    func testPairedWithBlockerSuppressesFoundIdleLineAndKeepsFootnote() throws {
        let denied = try ConnectionsFixture.list(FactsFixture.shell(
            paired: [ConnectionsFixture.pc("Office PC", state: .offline(lastSeen: nil))],
            localNetwork: .denied
        ))
        XCTAssertNil(denied.found)
        XCTAssertTrue(denied.showsFootnote)

        let unprimed = try ConnectionsFixture.list(FactsFixture.shell(
            paired: [ConnectionsFixture.pc("Office PC", state: .offline(lastSeen: nil))],
            localNetwork: .unknown,
            localNetworkPrimed: false
        ))
        XCTAssertNil(unprimed.found)
        XCTAssertTrue(unprimed.showsFootnote)
    }

    func testUnifiedConnectionsListsBothSatelliteAndMoonlightPairedAndFoundCards() throws {
        let satPaired = ConnectionsFixture.pc("Living Room PC", state: .online(latencyMs: 4, controllers: 1))
        let mlPaired = ConnectionFact(
            id: "moonlight:192.168.1.40",
            name: "Apollo Host",
            address: "192.168.1.40",
            kind: .moonlight,
            state: .offline(lastSeen: nil),
            boundControllerIds: ["pad-1"]
        )
        let mlFound = ConnectionFact(
            id: "moonlight:192.168.1.99",
            name: "Wolf Host",
            address: "192.168.1.99",
            kind: .moonlight,
            state: .needsPairing
        )
        let list = try ConnectionsFixture.list(FactsFixture.shell(
            paired: [satPaired, mlPaired],
            found: [mlFound],
            localNetwork: .allowed
        ))
        XCTAssertEqual(list.paired?.cards.map(\.id), ["Living Room PC", "moonlight:192.168.1.40"])
        XCTAssertEqual(list.paired?.cards.last?.detail, "Moonlight host · 192.168.1.40")
        XCTAssertEqual(list.paired?.cards.last?.slotMeter?.summary, "1 of 4")
        XCTAssertEqual(list.paired?.cards.last?.page, .pcDetail(id: "moonlight:192.168.1.40"))
        XCTAssertEqual(list.found?.cards.map(\.id), ["moonlight:192.168.1.99"])
        XCTAssertEqual(list.found?.cards.first?.detail, "Moonlight host · 192.168.1.99")
        XCTAssertNil(list.found?.idle)
        XCTAssertTrue(list.showsFootnote)
    }
}
