// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import XCTest
@testable import Dish

/// The Add a PC by address sheet, and the words for every connection failure.
final class AddressMappersTests: XCTestCase {

    private func sheet(
        transport: CustomConnectionTransport = .satellite,
        draft: String = "",
        rejected: Bool = false,
        added: AddedByAddressFact? = nil,
        addedMoonlight: AddedMoonlightByAddressFact? = nil
    ) -> AddByAddressSheetState {
        addByAddressSheetState(
            transport: transport,
            draft: draft,
            rejected: rejected,
            added: added,
            addedMoonlight: addedMoonlight
        )
    }

    private func added(reaching: Bool, failure: ConnectionFailure? = nil) -> AddedByAddressFact {
        AddedByAddressFact(id: "wifi:192.168.1.50:9876", reaching: reaching, failure: failure)
    }

    func testEditingAnAddressOpensTheSheetOnTheConnectionsOwnTransportAndValues() {
        let satellite = ConnectionAddressInfo(kind: .satellite, address: "192.168.1.24:9555", udpPort: "9900")
        XCTAssertEqual(
            editAddressPrefill(id: "den-1", info: satellite),
            CustomConnectionPrefill(transport: .satellite, address: "192.168.1.24:9555", udpPort: "9900", editingConnectionId: "den-1")
        )
        let moonlight = ConnectionAddressInfo(kind: .moonlight, address: "192.168.1.40", udpPort: "")
        XCTAssertEqual(
            editAddressPrefill(id: "host-1", info: moonlight),
            CustomConnectionPrefill(transport: .moonlight, address: "192.168.1.40", udpPort: "", editingConnectionId: "host-1")
        )
    }

    func testTheSheetAsksForAnAddressAndNamesTheDefaultPort() {
        let state = sheet()
        XCTAssertEqual(state.title, "Custom connection")
        XCTAssertEqual(state.transportLabel, "Connection type")
        XCTAssertEqual(state.transportOptions.map(\.title), ["Auto", "Satellite", "Moonlight host"])
        XCTAssertTrue(state.showsUdpAdvanced)
        XCTAssertEqual(state.prompt, "Enter the PC’s IP address or hostname.")
        XCTAssertEqual(state.placeholder, "192.168.1.50")
        XCTAssertEqual(state.footnote, "Dish uses port 9443 unless you add another.")
        XCTAssertEqual(state.advancedTitle, "Advanced")
        XCTAssertEqual(state.udpPortTitle, "UDP port")
        XCTAssertEqual(state.connect, "Connect")
        XCTAssertEqual(state.cancel, "Cancel")
        XCTAssertEqual(state.done, "Done")
        XCTAssertNil(state.error)
        XCTAssertFalse(state.connecting)
    }

    func testMoonlightTransportHidesUdpAdvancedAndReportsProbingAndFailure() {
        let idle = sheet(transport: .moonlight)
        XCTAssertEqual(idle.title, "Custom connection")
        XCTAssertEqual(idle.transport, .moonlight)
        XCTAssertFalse(idle.showsUdpAdvanced)
        XCTAssertEqual(idle.footnote, "Dish uses port 47989 unless you add another.")

        let probing = sheet(
            transport: .moonlight,
            draft: "192.168.1.80",
            addedMoonlight: AddedMoonlightByAddressFact(address: "192.168.1.80", connecting: true, notAnswered: false)
        )
        XCTAssertTrue(probing.connecting)
        XCTAssertFalse(probing.connectEnabled)
        XCTAssertNil(probing.error)

        let failed = sheet(
            transport: .moonlight,
            draft: "192.168.1.80",
            addedMoonlight: AddedMoonlightByAddressFact(address: "192.168.1.80", connecting: false, notAnswered: true)
        )
        XCTAssertFalse(failed.connecting)
        XCTAssertTrue(failed.connectEnabled)
        XCTAssertEqual(failed.error, "No Moonlight host answered at 192.168.1.80.")
    }

    func testConnectWaitsForSomethingTyped() {
        XCTAssertFalse(sheet(draft: "").connectEnabled)
        XCTAssertFalse(sheet(draft: "   ").connectEnabled)
        XCTAssertTrue(sheet(draft: " 192.168.1.5 ").connectEnabled)
    }

    func testARejectedAddressIsWordedIncludingBareIPv6Guidance() {
        let state = sheet(draft: "999.999.999.999", rejected: true)
        XCTAssertEqual(state.error, "Enter an IPv4 address like 192.168.1.50 (optionally :port)")
        XCTAssertFalse(state.connecting)
        XCTAssertTrue(state.connectEnabled, "a corrected address can be sent again")
        let bareIPv6 = sheet(draft: "fd00::1", rejected: true)
        XCTAssertEqual(bareIPv6.error, "Wrap IPv6 addresses in brackets, like [fd00::1]:9443.")
    }

    func testWhileConnectingTheSheetSpinsAndTheButtonWaits() {
        let state = sheet(draft: "192.168.1.50", added: added(reaching: true))
        XCTAssertTrue(state.connecting)
        XCTAssertFalse(state.connectEnabled)
        XCTAssertNil(state.error)
    }

    func testAFailureOfTheAttemptIsWordedAndStopsTheSpinner() {
        let state = sheet(draft: " 192.168.1.50 ", added: added(reaching: false, failure: .unreachable(detail: "timed out")))
        XCTAssertEqual(state.error, "Couldn’t reach 192.168.1.50. Make sure it’s on and on your network.")
        XCTAssertFalse(state.connecting)
        XCTAssertTrue(state.connectEnabled)
    }

    /// A PC that answered and rests, its pairing the pair sheet's business,
    /// leaves the sheet quiet.
    func testAPCThatAnsweredLeavesTheSheetQuiet() {
        let state = sheet(draft: "192.168.1.50", added: added(reaching: false))
        XCTAssertNil(state.error)
        XCTAssertFalse(state.connecting)
        XCTAssertFalse(state.completed)
        XCTAssertTrue(state.connectEnabled)
    }

    func testCompletedAlreadyPairedSatelliteAndMoonlightTriggerSheetDismissal() {
        let satelliteDone = sheet(
            transport: .satellite,
            draft: "192.168.1.50",
            added: AddedByAddressFact(id: "mid:den", reaching: false, failure: nil, completed: true)
        )
        XCTAssertTrue(satelliteDone.completed)
        XCTAssertFalse(satelliteDone.connecting)
        XCTAssertNil(satelliteDone.error)

        let moonlightDone = sheet(
            transport: .moonlight,
            draft: "192.168.1.80",
            addedMoonlight: AddedMoonlightByAddressFact(address: "192.168.1.80", connecting: false, notAnswered: false, completed: true)
        )
        XCTAssertTrue(moonlightDone.completed)
        XCTAssertFalse(moonlightDone.connecting)
        XCTAssertNil(moonlightDone.error)

        // Rejected input or failure never reports completed.
        let rejectedDone = sheet(
            transport: .satellite,
            draft: "192.168.1.50",
            rejected: true,
            added: AddedByAddressFact(id: "mid:den", reaching: false, failure: nil, completed: true)
        )
        XCTAssertFalse(rejectedDone.completed)
    }

    func testEveryFailureHasItsWords() {
        let name = "192.168.1.50"
        let expected: [(ConnectionFailure, String)] = [
            (.identityChanged, "This satellite's security identity changed. If it was reinstalled, forget it here and pair again."),
            (.protocolMismatch, "192.168.1.50 is running a different Satellite version. Update both, then pair again."),
            (.dishUpdateRequired, "Dish update required"),
            (.satelliteUpdateRequired, "Satellite update required"),
            (.approvalDeclined, "The operator declined the pairing."),
            (.approvalTimedOut, "The code expired before your PC answered."),
            (.repairNeeded, "This satellite no longer recognizes this device. Re-pair needed."),
            (.unreachable(detail: "x"), "Couldn’t reach 192.168.1.50. Make sure it’s on and on your network."),
            (.noSharedKey, "Needs pairing"),
            (.sessionRefused(detail: nil), "The satellite accepted, but the controller link would not open. Try again."),
            (.badSessionMaterial, "The satellite accepted, but the controller link would not open. Try again."),
            (.sessionLinkFailed, "The satellite accepted, but the controller link would not open. Try again."),
            (.controllerNotApplied, "The PC refused the controller."),
            (.noServersFound, "No PCs found yet."),
            (.localNetworkDenied, "Dish can’t see your network"),
            (.pairingRejected(detail: nil), "That PIN wasn’t accepted. Check the code on 192.168.1.50 and try again."),
            (
                .dataPathBlocked,
                "No data gets through to 192.168.1.50. The network may block traffic between devices, or the PC’s firewall does."
            ),
            (.sessionReplaced, "Another device took over 192.168.1.50. Connect to take it back."),
            (.serverBusy, "PC is busy"),
            (.satelliteStopped, "Satellite stopped"),
            (.disconnectedOnPC, "Disconnected on PC")
        ]
        for (failure, text) in expected {
            XCTAssertEqual(connectionFailureText(failure, name: name), text)
        }
    }
}
