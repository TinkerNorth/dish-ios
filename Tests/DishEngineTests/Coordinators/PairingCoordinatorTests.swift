// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// The pairing cards by the coordinator alone: Moonlight hosts that are
/// remembered but say nothing, and the events a host would send, handed in.
/// A satellite's card against a satellite that answers is
/// `PairingCoordinatorSatelliteTests`.
@MainActor
final class PairingCoordinatorTests: XCTestCase {

    @MainActor
    private struct Rig {
        let pairing: PairingCoordinator
        let network: NetworkStack
        let device: DevicePreferenceStore
        let den = MoonlightHost(name: "Den", address: "10.0.0.9", httpPort: 47989)
        let office = MoonlightHost(name: "Office", address: "10.0.0.10", httpPort: 47989)
    }

    private func makeRig() throws -> Rig {
        let defaults = try TestDefaults.fresh(self)
        let network = TestNetwork.stack(defaults: defaults)
        let device = DevicePreferenceStore(defaults: defaults)
        let rig = Rig(pairing: PairingCoordinator(network: network, device: device), network: network, device: device)
        network.moonlight.rememberPaired(rig.den, paired: false, answeredUniqueId: "uid-den")
        network.moonlight.rememberPaired(rig.office, paired: false, answeredUniqueId: "uid-office")
        return rig
    }

    func testNoCardIsOpenUntilAPairingBegins() throws {
        let rig = try makeRig()

        XCTAssertNil(rig.pairing.openPairing)
        XCTAssertNil(rig.pairing.openMoonlightPairing)
        XCTAssertNil(rig.pairing.activePairingSheetId)
        XCTAssertNil(rig.pairing.activePairing(for: rig.den.id), "a Moonlight host has no satellite card")
        XCTAssertNil(rig.pairing.activePairing(for: "nobody"))
        XCTAssertEqual(rig.pairing.pairingAttempts, [:])
    }

    func testAMoonlightCardShowsThePINItsHostMintedAndClosesWhenThatHostIsPaired() throws {
        let rig = try makeRig()
        var paired: [String] = []
        rig.pairing.wire { $0.onMoonlightPaired = { paired.append($0) } }

        rig.pairing.beginPairing(serverId: rig.den.id)
        XCTAssertEqual(rig.pairing.moonlightPairingTargetId, rig.den.id)
        XCTAssertEqual(rig.pairing.activePairingSheetId, rig.den.id)
        XCTAssertNil(rig.pairing.openMoonlightPairing?.pin)

        rig.pairing.handleMoonlight(.pairingPinReady(host: rig.office, pin: "9999"))
        XCTAssertNil(rig.pairing.openMoonlightPairing?.pin, "another host's PIN is not this card's")
        rig.pairing.handleMoonlight(.pairingPinReady(host: rig.den, pin: "1234"))
        XCTAssertEqual(rig.pairing.openMoonlightPairing?.pin, "1234")
        XCTAssertEqual(rig.pairing.moonlightPin, MoonlightPinPrompt(host: rig.den, pin: "1234"))

        rig.pairing.handleMoonlight(.paired(rig.den))

        XCTAssertNil(rig.pairing.openMoonlightPairing)
        XCTAssertNil(rig.pairing.moonlightPin)
        XCTAssertEqual(paired, [rig.den.id])
    }

    func testAFailedPairingStaysOnItsCardUntilANewCodeIsAskedFor() throws {
        let rig = try makeRig()
        let failure = MoonlightPairingFailure(phase: 2, kind: .noChallengeResponse, httpStatus: 200, hostSaid: "")
        rig.pairing.beginPairing(serverId: rig.den.id)
        rig.pairing.handleMoonlight(.pairingPinReady(host: rig.den, pin: "1234"))

        rig.pairing.handleMoonlight(.pairingFailed(host: rig.office, reason: failure))
        XCTAssertNil(rig.pairing.openMoonlightPairing?.failure, "another host's failure is not this card's")
        rig.pairing.handleMoonlight(.pairingFailed(host: rig.den, reason: failure))
        XCTAssertEqual(rig.pairing.openMoonlightPairing?.failure, failure)
        XCTAssertNil(rig.pairing.openMoonlightPairing?.pin, "a failed PIN is gone")

        rig.pairing.newCode(rig.den.id)
        XCTAssertNil(rig.pairing.openMoonlightPairing?.failure)
        XCTAssertEqual(rig.pairing.moonlightPairingTargetId, rig.den.id, "the card stays open for the new code")
    }

    func testOpeningACardCancelsTheOneThatWasOpen() throws {
        let rig = try makeRig()
        var cancelled: [String] = []
        rig.pairing.wire { $0.onPairingCancelled = { cancelled.append($0) } }
        rig.pairing.beginPairing(serverId: rig.den.id)
        rig.pairing.handleMoonlight(.pairingPinReady(host: rig.den, pin: "1234"))

        rig.pairing.beginPairing(serverId: rig.office.id)

        XCTAssertEqual(rig.pairing.moonlightPairingTargetId, rig.office.id)
        XCTAssertEqual(cancelled, [rig.den.id])
        XCTAssertNil(rig.pairing.moonlightPin, "the cancelled card's PIN goes with it")
    }

    func testCancellingClosesTheCardAndTellsWhoWaitedOnIt() throws {
        let rig = try makeRig()
        var cancelled: [String] = []
        rig.pairing.wire { $0.onPairingCancelled = { cancelled.append($0) } }
        rig.pairing.beginPairing(serverId: rig.den.id)

        rig.pairing.cancelPairing(rig.den.id)

        XCTAssertNil(rig.pairing.openMoonlightPairing)
        XCTAssertNil(rig.pairing.activePairingSheetId)
        XCTAssertEqual(cancelled, [rig.den.id])
    }

    func testAHostsOtherEventsLeaveTheCardAsItIs() throws {
        let rig = try makeRig()
        rig.pairing.beginPairing(serverId: rig.den.id)
        rig.pairing.handleMoonlight(.pairingPinReady(host: rig.den, pin: "1234"))
        let before = rig.pairing.openMoonlightPairing

        rig.pairing.handleMoonlight(.endedByHost(rig.den))
        rig.pairing.handleMoonlight(.noHostAnswered(address: rig.den.address))

        XCTAssertEqual(rig.pairing.openMoonlightPairing, before)
    }

    func testRenamingThisDeviceIsKeptWhateverTheCard() throws {
        let rig = try makeRig()

        rig.pairing.renameThisIPhone(rig.den.id, to: "  Living room iPad ")

        XCTAssertEqual(rig.device.state, "Living room iPad")
        XCTAssertNil(rig.pairing.moonlightPairingTargetId, "a rename opens no card")
    }

    func testDirectMoonlightPairingAndRelayPinHelpersManageTargetsCleanly() throws {
        let rig = try makeRig()
        rig.pairing.setPendingRelayPin("654321")
        rig.pairing.clearPendingRelayPin()

        rig.pairing.pairMoonlight(rig.den.id)
        rig.pairing.handleMoonlight(.pairingPinReady(host: rig.den, pin: "1234"))
        XCTAssertEqual(rig.pairing.moonlightPin?.pin, "1234")

        rig.pairing.newMoonlightCode(rig.den.id)
        XCTAssertNil(rig.pairing.moonlightPin, "newMoonlightCode clears the prior PIN before re-pairing")

        rig.pairing.handleMoonlight(.pairingPinReady(host: rig.den, pin: "5678"))
        rig.pairing.cancelMoonlightPairing(rig.den.id)
        XCTAssertNil(rig.pairing.moonlightPin)
    }
}
