// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import Foundation
import SwiftUI
import XCTest

/// The Apple TV Connections page and its Add PC form: which card speaks for
/// the local network, the paired and the found rows, what the scan button and
/// the found section say, and when an address can be submitted.
final class TVConnectionsPageMappersTests: XCTestCase {

    private let words = L10n.app
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func pc(
        _ id: String = "pc-1",
        name: String = "Den PC",
        kind: ConnectionKind = .satellite,
        state: ConnectionState = .online(latencyMs: 3, controllers: 0)
    ) -> ConnectionFact {
        ConnectionFact(id: id, name: name, address: "192.168.1.50", kind: kind, state: state)
    }

    private func page(
        paired: [ConnectionFact] = [],
        found: [ConnectionFact] = [],
        scanning: Bool = false,
        localNetwork: LocalNetworkStatus = .allowed,
        primed: Bool = true,
        deduplicated: [DeduplicatedHost] = []
    ) -> TVConnectionsPageState {
        let facts = ConnectionsFacts(
            paired: paired,
            found: found,
            scanning: scanning,
            localNetwork: localNetwork,
            localNetworkPrimed: primed,
            now: now
        )
        return tvConnectionsPageState(facts: facts, deduplicated: deduplicated, words: words)
    }

    // MARK: - The page

    func testThePrimerSpeaksUntilTheNetworkWasAskedForAndTheDeniedCardAfter() {
        XCTAssertEqual(page(primed: false).networkCard, .primer)
        XCTAssertEqual(page(localNetwork: .denied, primed: false).networkCard, .primer, "the primer comes before the answer")
        XCTAssertEqual(page(localNetwork: .denied).networkCard, .denied)
        XCTAssertNil(page(localNetwork: .allowed).networkCard)
        XCTAssertNil(page(localNetwork: .unknown).networkCard)
    }

    func testThePairedSectionShowsOnlyWithAPairedPCAndARowSaysItsStatusAndItsKind() throws {
        XCTAssertFalse(page().showsPaired)
        XCTAssertEqual(page().paired.map(\.id), [])

        let state = page(paired: [pc(), pc("pc-2", name: "", kind: .moonlight, state: .offline(lastSeen: nil))])
        XCTAssertTrue(state.showsPaired)
        XCTAssertEqual(state.paired.map(\.id), ["pc-1", "pc-2"])
        let online = try XCTUnwrap(state.paired.first)
        XCTAssertEqual(online.name, "Den PC")
        XCTAssertEqual(online.statusColor, DishTheme.success)
        XCTAssertEqual(
            online.summary,
            [words.online, words.latency(3), words.setupSatellite, "192.168.1.50"].joined(separator: lineSeparator)
        )
        let offline = try XCTUnwrap(state.paired.last)
        XCTAssertEqual(offline.name, "192.168.1.50", "a PC without a name goes by its address")
        XCTAssertEqual(offline.statusColor, DishTheme.muted)
        XCTAssertEqual(offline.summary, [words.offline, words.moonlightHost, "192.168.1.50"].joined(separator: lineSeparator))
    }

    func testAFoundRowOffersToPairOrToShowTheCodeItAlreadyAskedFor() throws {
        let waiting = ConnectionFact(
            id: "asked",
            name: "Office PC",
            address: "10.0.0.7",
            kind: .satellite,
            state: .needsPairing,
            activePairingPin: "1234"
        )
        let state = page(found: [found("new", address: "10.0.0.5"), waiting])
        XCTAssertEqual(state.found.map(\.id), ["new", "asked"])
        let new = try XCTUnwrap(state.found.first)
        XCTAssertEqual(new.name, "new")
        XCTAssertEqual(new.detail, [words.setupSatellite, "10.0.0.5"].joined(separator: lineSeparator))
        XCTAssertEqual(new.actionTitle, words.pair)
        XCTAssertEqual(state.found.last?.actionTitle, words.showCode)
        XCTAssertNil(state.noFoundText, "rows are listed, so nothing stands in for them")
    }

    func testTheFoundRowsAreTheDeduplicatedOnes() {
        let all = [found("sat", address: "10.0.0.5"), found("ml", address: "10.0.0.5")]
        XCTAssertEqual(page(found: all, deduplicated: [host("sat", ip: "10.0.0.5")]).found.map(\.id), ["sat"])
    }

    func testTheScanButtonAndTheFoundSectionSayWhetherDishIsLooking() {
        let idle = page()
        XCTAssertFalse(idle.scanning)
        XCTAssertEqual(idle.scanTitle, words.scanAgain)
        XCTAssertNil(idle.foundDetail)
        XCTAssertEqual(idle.noFoundText, words.noNewPCsFound)

        let looking = page(scanning: true)
        XCTAssertTrue(looking.scanning)
        XCTAssertEqual(looking.scanTitle, words.searching)
        XCTAssertEqual(looking.foundDetail, words.searching)
        XCTAssertEqual(looking.noFoundText, words.lookingForPCsOnYourNetwork)

        let lookingWithOneFound = page(found: [found("new", address: "10.0.0.5")], scanning: true)
        XCTAssertEqual(lookingWithOneFound.foundDetail, words.searching)
        XCTAssertNil(lookingWithOneFound.noFoundText)
    }

    // MARK: - Rows and Add PC

    private func host(_ id: String, ip: String) -> DeduplicatedHost {
        DeduplicatedHost(
            id: id,
            name: id,
            ip: ip,
            normalizedMac: nil,
            activeProtocol: .satellite,
            activeSoftware: .satellite,
            activeId: id,
            availableProtocols: [.satellite],
            candidates: [],
            isPaired: false
        )
    }

    private func found(_ id: String, address: String) -> ConnectionFact {
        ConnectionFact(id: id, name: id, address: address, kind: .satellite, state: .needsPairing)
    }

    func testAPCFoundTwiceIsListedOnceUnderTheEntryDeduplicationKept() {
        let all = [found("sat", address: "10.0.0.5"), found("ml", address: "10.0.0.5"), found("other", address: "10.0.0.9")]
        XCTAssertEqual(
            tvDeduplicatedFoundConnections(found: all, deduplicated: [host("sat", ip: "10.0.0.5")]).map(\.id),
            ["sat", "other"],
            "the second protocol of a covered address goes; an address nothing covers stays"
        )
        XCTAssertEqual(tvDeduplicatedFoundConnections(found: all, deduplicated: []).map(\.id), ["sat", "ml", "other"])
    }

    func testAConnectionRowGoesByItsNameAndByItsAddressWhenItHasNone() {
        XCTAssertEqual(tvConnectionRowName(pc(name: "Den PC")), "Den PC")
        XCTAssertEqual(tvConnectionRowName(pc(name: "")), "192.168.1.50")
    }

    func testAnAddressIsRefusedInTheWordsOfWhatIsWrongWithIt() {
        XCTAssertNil(tvAddPcValidationError("192.168.1.50", words: words))
        XCTAssertNil(tvAddPcValidationError("  den-pc.local:9877  ", words: words), "surrounding space is not part of the address")
        XCTAssertNil(tvAddPcValidationError("[fe80::1]", words: words))
        XCTAssertEqual(tvAddPcValidationError("fe80::1", words: words), words.ipv6BracketsRequired)
        XCTAssertEqual(tvAddPcValidationError("192.168.1.50:99999", words: words), words.invalidPort)
        XCTAssertEqual(tvAddPcValidationError("den pc", words: words), words.invalidAddress)
        XCTAssertEqual(tvAddPcValidationError("   ", words: words), words.invalidAddress)
    }

    func testAddPCCanBeSubmittedOnceSomethingIsTypedAndNoProbeRuns() {
        XCTAssertTrue(tvCanSubmitAddPc(probing: false, address: "192.168.1.50"))
        XCTAssertFalse(tvCanSubmitAddPc(probing: true, address: "192.168.1.50"))
        XCTAssertFalse(tvCanSubmitAddPc(probing: false, address: ""))
        XCTAssertFalse(tvCanSubmitAddPc(probing: false, address: " \n "))
    }
}
