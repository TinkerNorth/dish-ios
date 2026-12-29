// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Pairing through the model, both paths at once: the card opens on the
/// operator request with a fresh client PIN, the operator's approval or the
/// typed PIN lands the key and opens the session, the card closes when the
/// session takes over, and a wrong PIN, a cancel and a new code each leave
/// the card as it should read.
@MainActor
final class AppModelPairingTests: XCTestCase {

    private var fixture: SatelliteModelFixture!

    override func setUp() async throws {
        fixture = try SatelliteModelFixture(self)
        fixture.satellite.pairingKeyHex = nil
        let scanned = await fixture.scan()
        XCTAssertTrue(scanned, "the satellite was heard, as a row's Pair needs")
    }

    override func tearDown() async throws {
        fixture?.tearDown()
        fixture = nil
    }

    private var container: AppContainer {
        fixture.container
    }

    func testBeginPairingOpensTheCardOnAFreshOperatorRequest() async throws {
        container.connectionsStore.beginPairing(serverId: fixture.serverId)
        let card = try XCTUnwrap(container.connectionsStore.openPairing)
        XCTAssertEqual(card.server.id, fixture.serverId)
        XCTAssertEqual(card.attempt.phase, .awaiting)
        XCTAssertEqual(card.attempt.clientPin.count, 4)
        XCTAssertTrue(card.attempt.clientPin.allSatisfy(\.isNumber))
        let filed = await fixture.waitUntil { self.fixture.satellite.lastClientPin == card.attempt.clientPin }
        XCTAssertTrue(filed, "the satellite holds the request with the card's PIN")
    }

    func testTheOperatorsApprovalOpensTheSessionAndClosesTheCard() async {
        container.connectionsStore.beginPairing(serverId: fixture.serverId)
        let filed = await fixture.waitUntil { self.fixture.satellite.lastClientPin != nil }
        XCTAssertTrue(filed)
        fixture.satellite.approveClientPin()
        let live = await fixture.waitUntil { self.fixture.network.wifi.get(self.fixture.serverId)?.state == .live }
        XCTAssertTrue(live)
        let closed = await fixture.waitUntil { self.container.connectionsStore.openPairing == nil }
        XCTAssertTrue(closed, "the session took over from the card")
        XCTAssertEqual(container.shellFacts.paired.map(\.id), [fixture.serverId])
    }

    func testATypedPinPairsAndStopsTheOperatorRequest() async {
        container.connectionsStore.beginPairing(serverId: fixture.serverId)
        container.connectionsStore.submitPin(fixture.serverId, pin: fixture.satellite.operatorPin)
        let live = await fixture.waitUntil { self.fixture.network.wifi.get(self.fixture.serverId)?.state == .live }
        XCTAssertTrue(live)
        XCTAssertNil(container.connectionsStore.openPairing)
        XCTAssertNotNil(fixture.keyStore.pairingKeyHex(for: fixture.serverId))
    }

    func testAWrongPinIsRejectedOnTheCardAndTheRequestStands() async {
        container.connectionsStore.beginPairing(serverId: fixture.serverId)
        container.connectionsStore.submitPin(fixture.serverId, pin: "0000")
        let rejected = await fixture.waitUntil { self.container.connectionsStore.openPairing?.attempt.rejection == .wrongPin }
        XCTAssertTrue(rejected)
        XCTAssertEqual(container.connectionsStore.openPairing?.attempt.rejections, 1)
        XCTAssertEqual(container.connectionsStore.openPairing?.attempt.phase, .awaiting, "the operator request still runs beside it")
    }

    func testCancelClosesTheCardAndStopsThePoll() {
        container.connectionsStore.beginPairing(serverId: fixture.serverId)
        container.connectionsStore.cancelPairing(fixture.serverId)
        XCTAssertNil(container.connectionsStore.openPairing)
        XCTAssertNil(container.connectionsStore.pairingAttempts[fixture.serverId])
        XCTAssertNil(container.pairingTarget)
    }

    func testANewCodeFilesAFreshRequest() async {
        container.connectionsStore.beginPairing(serverId: fixture.serverId)
        container.connectionsStore.newCode(fixture.serverId)
        XCTAssertEqual(container.connectionsStore.openPairing?.attempt.phase, .awaiting)
        let fresh = container.connectionsStore.openPairing?.attempt.clientPin
        let filed = await fixture.waitUntil { fresh != nil && self.fixture.satellite.lastClientPin == fresh }
        XCTAssertTrue(filed, "the satellite holds the new code")
    }

    func testAConnectWithoutAKeyOpensTheCard() async {
        container.connectionsStore.connect(fixture.serverId)
        let opened = await fixture.waitUntil { self.container.connectionsStore.openPairing != nil }
        XCTAssertTrue(opened, "a reachable satellite with no key asks for a PIN")
        XCTAssertEqual(container.connectionsStore.openPairing?.server, fixture.server, "the card names the satellite that asked")
        XCTAssertNil(container.connectionsStore.connectionsFacts.found.first?.notice, "a PC that answered left no failure")
    }

    /// Rename this iPhone: the name the satellite sees changes, and the
    /// request is filed again so the operator reads the new name.
    func testRenamingThisIPhoneFilesAFreshRequestUnderTheNewName() async throws {
        container.connectionsStore.beginPairing(serverId: fixture.serverId)
        let before = try XCTUnwrap(container.connectionsStore.openPairing?.attempt.clientPin)
        let filed = await fixture.waitUntil { self.fixture.satellite.lastClientPin == before }
        XCTAssertTrue(filed)
        container.connectionsStore.renameThisIPhone(fixture.serverId, to: "Den iPhone")
        XCTAssertEqual(container.shellFacts.preferences.deviceName, "Den iPhone")
        let fresh = try XCTUnwrap(container.connectionsStore.openPairing?.attempt.clientPin)
        XCTAssertNotEqual(fresh, before, "a new code carries the new name")
        let refiled = await fixture.waitUntil { self.fixture.satellite.lastClientPin == fresh }
        XCTAssertTrue(refiled)
    }

    func testUnpairedPCStaysInFoundWithActivePinAndServerCacheSurvivesMdnsChurn() throws {
        container.connectionsStore.beginPairing(serverId: fixture.serverId)
        let card = try XCTUnwrap(container.connectionsStore.openPairing)
        XCTAssertTrue(
            container.connectionsStore.connectionsFacts.paired.isEmpty,
            "unpaired PC must never jump into Paired during active pairing"
        )
        let found = try XCTUnwrap(container.connectionsStore.connectionsFacts.found.first { $0.id == fixture.serverId })
        XCTAssertEqual(found.activePairingPin, card.attempt.clientPin)
        XCTAssertEqual(container.connectionsStore.activePairing(for: fixture.serverId)?.attempt.clientPin, card.attempt.clientPin)

        // Re-entering beginPairing while awaiting preserves the live PIN instead of wiping countdown.
        container.connectionsStore.beginPairing(serverId: fixture.serverId)
        XCTAssertEqual(container.connectionsStore.openPairing?.attempt.clientPin, card.attempt.clientPin)

        // Dropping discoveredServers (simulating mDNS churn) still resolves knownServer via serverCache.
        let legacyAlias = "wifi:\(fixture.server.ip):\(fixture.server.udpPort)"
        fixture.network.wifi.discoveredServers = []
        XCTAssertEqual(fixture.network.wifi.knownServer(fixture.serverId)?.id, fixture.serverId)
        XCTAssertEqual(fixture.network.wifi.knownServer(legacyAlias)?.id, fixture.serverId)

        // Try again always mints a strictly fresh 4-digit PIN.
        container.connectionsStore.newCode(fixture.serverId)
        let nextPin = try XCTUnwrap(container.connectionsStore.openPairing?.attempt.clientPin)
        XCTAssertNotEqual(nextPin, card.attempt.clientPin)
    }
}
