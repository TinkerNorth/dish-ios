// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI
import XCTest
@testable import Dish

/// The clock and the PCs the Connections tests draw.
private enum ConnectionsFixture {
    static let yesterday = FactsFixture.now.addingTimeInterval(-86400)
    static let settings = URL(string: "app-settings:")

    static func pc(_ name: String, kind: ConnectionKind = .satellite, state: ConnectionState) -> ConnectionFact {
        ConnectionFact(id: name, name: name, address: "192.168.1.40", kind: kind, state: state)
    }

    static func page(_ facts: ShellFacts) -> ConnectionsContent {
        connectionsPageState(facts: facts.connectionsFacts, settingsURL: settings).content
    }

    static func list(_ facts: ShellFacts) throws -> ConnectionsListState {
        guard case let .list(list) = page(facts) else { throw NotAList() }
        return list
    }
}

/// The page drew an empty state where the test expected sections.
private struct NotAList: Error {}

/// The D-49 3-group context menu items the tests expect.
private enum ConnectionItems {
    static func open(_ id: String) -> RowActionItem<ConnectionRowAction> {
        RowActionItem(action: .open(id: id), title: "Open", symbol: RowActionSymbol.openDetail, destructive: false)
    }

    static func pair(_ id: String) -> RowActionItem<ConnectionRowAction> {
        RowActionItem(action: .pair(serverId: id), title: "Pair", symbol: RowActionSymbol.pair, destructive: false)
    }

    static func repair(_ id: String) -> RowActionItem<ConnectionRowAction> {
        RowActionItem(action: .pair(serverId: id), title: "Re-pair", symbol: RowActionSymbol.repair, destructive: false)
    }

    static func connect(_ id: String) -> RowActionItem<ConnectionRowAction> {
        RowActionItem(action: .connect(id: id), title: "Connect", symbol: RowActionSymbol.connect, destructive: false)
    }

    static func disconnect(_ id: String) -> RowActionItem<ConnectionRowAction> {
        RowActionItem(action: .disconnect(id: id), title: "Disconnect", symbol: RowActionSymbol.disconnect, destructive: false)
    }

    static func openMouse(_ id: String) -> RowActionItem<ConnectionRowAction> {
        RowActionItem(action: .openMouse(id: id), title: "Open mouse", symbol: DishSymbol.mouse, destructive: false)
    }

    static func forget(_ id: String) -> RowActionItem<ConnectionRowAction> {
        RowActionItem(action: .forget(id: id), title: "Forget", symbol: RowActionSymbol.forget, destructive: true)
    }

    /// A paired PC's D-49 3-group menu: (1) Open, (2) state-available actions, (3) Forget.
    static func paired(_ actions: [RowActionItem<ConnectionRowAction>], _ id: String) -> RowActionsState<ConnectionRowAction> {
        RowActionsState(open: [open(id)], actions: actions, destructive: [forget(id)])
    }
}

/// The Connections tab (D1, D3).
final class ConnectionsMappersTests: XCTestCase {

    func testThePageIsTitledAndItsToolbarShowsScanAgainAndCustomConnection() {
        let state = connectionsPageState(facts: FactsFixture.shell().connectionsFacts, settingsURL: nil)
        XCTAssertEqual(state.title, "Connections")
        XCTAssertEqual(state.add, "Custom connection")
        XCTAssertEqual(state.scan, "Scan again")
        XCTAssertTrue(state.scanEnabled)
    }

    func testUnprimedUnknownLocalNetworkShowsInlinePrimerAndDisablesScanAgain() throws {
        let unprimed = ConnectionsFacts(
            paired: [ConnectionsFixture.pc("Office PC", state: .offline(lastSeen: nil))],
            found: [],
            scanning: true,
            localNetwork: .unknown,
            localNetworkPrimed: false,
            now: FactsFixture.now
        )
        let state = connectionsPageState(facts: unprimed, settingsURL: ConnectionsFixture.settings)
        XCTAssertFalse(state.scanEnabled, "unprimed Connections must disable Scan again so no unprimed OS alert fires")
        guard case let .list(list) = state.content else { return XCTFail("expected list") }
        XCTAssertEqual(list.primer, ConnectionsPrimerState(
            symbol: DishSymbol.wifi,
            title: "Let Dish find your PC",
            body: "Let Dish look for PCs on your Wi‑Fi, or set up a custom connection.",
            continueTitle: "Continue",
            customConnectionTitle: "Custom connection"
        ))
        XCTAssertNil(list.empty)
        XCTAssertNil(list.searching)
        XCTAssertNotNil(list.paired, "paired PCs remain visible beneath the primer")
        XCTAssertNil(list.found, "unprimed state does not show Searching loader")

        let zeroUnprimed = try ConnectionsFixture.list(FactsFixture.shell(scanning: true, localNetworkPrimed: false))
        XCTAssertNotNil(zeroUnprimed.primer)
        XCTAssertNil(zeroUnprimed.empty)
        XCTAssertEqual(zeroUnprimed.customConnection, "Custom connection")
    }

    func testWithLocalNetworkDeniedThePageKeepsPairedPCsAndMoonlightHostsVisibleBelowRecoveryCard() throws {
        let facts = FactsFixture.shell(
            paired: [ConnectionsFixture.pc("Office PC", state: .needsPairing)],
            found: [ConnectionsFixture.pc("Manual PC", state: .needsPairing)],
            scanning: true,
            localNetwork: .denied
        )
        let pageState = connectionsPageState(facts: facts.connectionsFacts, settingsURL: ConnectionsFixture.settings)
        XCTAssertFalse(pageState.scanEnabled)
        let list = try ConnectionsFixture.list(facts)
        let denied = NetworkDeniedState(
            title: "Dish can’t see your network",
            body: "Local Network is off for Dish, so it can’t find Satellite or send input to your PC. "
                + "Turn it on and Dish picks up where it left off.",
            openSettings: "Open Settings",
            settingsURL: ConnectionsFixture.settings,
            caption: "Settings › Dish › Local Network"
        )
        XCTAssertEqual(list.denied, denied)
        XCTAssertNil(list.primer)
        XCTAssertNil(list.empty)
        XCTAssertEqual(list.paired?.cards.map(\.id), ["Office PC"])
        XCTAssertEqual(list.found?.cards.map(\.id), ["Manual PC"])
        XCTAssertNil(list.searching, "denied suppresses searching spinner")
        XCTAssertEqual(list.customConnection, "Custom connection")

        let deniedZero = try ConnectionsFixture.list(FactsFixture.shell(localNetwork: .denied))
        XCTAssertEqual(deniedZero.denied, denied)
        XCTAssertNil(deniedZero.empty)
        XCTAssertNil(deniedZero.paired)
        XCTAssertEqual(deniedZero.customConnection, "Custom connection")
    }

    func testWithNothingPairedOrFoundShowsUnboxedZeroStateAndSingleGetSatellite() throws {
        let idle = try ConnectionsFixture.list(FactsFixture.shell())
        XCTAssertEqual(idle.empty, ConnectionsEmptyState(
            title: "No PCs found yet",
            body: "Install Satellite on a PC, or add a Moonlight host.",
            getSatellite: PageLink(title: "Get Satellite", url: DishLinks.satellite)
        ))
        XCTAssertEqual(idle.getSatellite, PageLink(title: "Get Satellite", url: DishLinks.satellite))
        XCTAssertNil(idle.found)

        let primedIdle = try ConnectionsFixture.list(FactsFixture.shell(localNetwork: .allowed))
        XCTAssertEqual(primedIdle.empty?.title, "No PCs found yet")
        XCTAssertNil(primedIdle.searching)
    }

    func testWhileScanningWithNoPCsShowsIndeterminateLookingPromptWithoutCardButtons() throws {
        let list = try ConnectionsFixture.list(FactsFixture.shell(scanning: true))
        XCTAssertNil(list.paired)
        XCTAssertNil(list.found)
        XCTAssertEqual(list.searching, "Looking for PCs on your network…")
        XCTAssertEqual(list.empty, ConnectionsEmptyState(
            title: nil,
            body: "Install Satellite on a PC, or add a Moonlight host.",
            getSatellite: PageLink(title: "Get Satellite", url: DishLinks.satellite)
        ))
        XCTAssertEqual(
            list.footnote,
            "Satellite is the fastest path. A Moonlight host works without installing anything new, at a little more latency."
        )
    }

    func testScanningAbovePairedPCsNeedsNoEmptyFoundHeader() throws {
        let facts = FactsFixture.shell(
            paired: [ConnectionsFixture.pc("Office PC", state: .offline(lastSeen: nil))],
            scanning: true
        )
        let list = try ConnectionsFixture.list(facts)
        XCTAssertNil(list.empty)
        XCTAssertEqual(list.searching, "Searching…")
        XCTAssertNil(list.found)
    }

    func testDiscoveredPCsShareThePageScanStatus() throws {
        let pc = ConnectionsFixture.pc("Den", state: .needsPairing)
        let list = try ConnectionsFixture.list(FactsFixture.shell(found: [pc], scanning: true))
        XCTAssertEqual(list.searching, "Searching…")
        XCTAssertEqual(list.found?.cards.map(\.id), ["Den"])
    }

    func testNoNetworkHidesProgressEvenIfABrowseIsStillRunning() {
        let facts = ConnectionsFacts(scanning: true, localNetwork: .allowed, now: FactsFixture.now, networkPath: .offline)
        let state = connectionsPageState(facts: facts, settingsURL: nil)
        guard case let .list(list) = state.content else { return XCTFail("expected list") }
        XCTAssertNil(list.searching)
        XCTAssertNotNil(state.networkBanner)
    }

    func testPairedPCsAreWordedByTheirState() throws {
        let list = try ConnectionsFixture.list(FactsFixture.shell(paired: [
            ConnectionsFixture.pc("Living Room PC", state: .online(latencyMs: 4, controllers: 3)),
            ConnectionsFixture.pc("Office PC", state: .offline(lastSeen: ConnectionsFixture.yesterday)),
            ConnectionsFixture.pc("Attic PC", kind: .moonlight, state: .offline(lastSeen: nil))
        ]))
        XCTAssertEqual(list.paired?.title, "Paired")
        XCTAssertEqual(list.paired?.cards.map(\.statusText), ["Online · 4 ms", "Offline · seen yesterday", "Offline"])
        XCTAssertEqual(list.paired?.cards.map(\.mark), [.dot(DishTheme.success), .dot(DishTheme.muted), .dot(DishTheme.muted)])
        XCTAssertEqual(list.paired?.cards.map(\.statusColor), [DishTheme.success, DishTheme.muted, DishTheme.muted])
        XCTAssertEqual(
            list.paired?.cards.map(\.symbol),
            ["antenna.radiowaves.left.and.right", "antenna.radiowaves.left.and.right", "desktopcomputer"]
        )
        XCTAssertEqual(
            list.found,
            FoundSectionState(
                title: "Found on network",
                cards: [],
                idle: FoundIdleState(
                    message: "No new PCs found",
                    getSatellite: PageLink(title: "Get Satellite", url: DishLinks.satellite)
                )
            ),
            "paired PCs with empty found and !scanning emits quiet idle line + Get Satellite"
        )
        XCTAssertFalse(list.showsFootnote, "legacy duplicate footnote hidden when Found idle renders")
    }

    func testAFoundPCThatNeedsPairingShowsItsAddressAndOffersPair() throws {
        let list = try ConnectionsFixture.list(FactsFixture.shell(found: [ConnectionsFixture.pc("Den PC", state: .needsPairing)]))
        let pair = ConnectionItems.pair("Den PC")
        let card = try XCTUnwrap(list.found?.cards.first)
        XCTAssertEqual(list.found?.title, "Found on network")
        XCTAssertNil(list.searching)
        XCTAssertEqual(card.id, "Den PC")
        XCTAssertEqual(card.symbol, "antenna.radiowaves.left.and.right")
        XCTAssertEqual(card.name, "Den PC")
        XCTAssertEqual(card.detail, "192.168.1.40")
        XCTAssertEqual(card.mark, .dot(DishTheme.warning))
        XCTAssertEqual(card.actionsBar.map(\.action), [.pair(serverId: "Den PC")])
        XCTAssertEqual(card.menu, RowActionsState(actions: [pair]))
        XCTAssertNil(card.page)
        XCTAssertNil(card.forget)
    }

    /// A PC typed by its address has no name until it is paired: its card is
    /// titled by the address and offers Pair like any found PC.
    func testAFoundPCWithNoNameIsTitledByItsAddress() throws {
        let typed = ConnectionFact(id: "wifi:192.168.1.50:9876", name: "", address: "192.168.1.50", kind: .satellite, state: .needsPairing)
        let list = try ConnectionsFixture.list(FactsFixture.shell(found: [typed]))
        let card = try XCTUnwrap(list.found?.cards.first)
        XCTAssertEqual(card.name, "192.168.1.50")
        XCTAssertEqual(card.actionsBar.map(\.action), [.pair(serverId: "wifi:192.168.1.50:9876")])
    }

    /// A paired card opens its PC's page; one that is offline offers Connect
    /// and one whose key the PC revoked offers Re-pair.
    func testPairedRowsOpenTheirPageAndOfferConnectOrPair() throws {
        let list = try ConnectionsFixture.list(FactsFixture.shell(paired: [
            ConnectionsFixture.pc("Living Room PC", state: .online(latencyMs: 4, controllers: 3)),
            ConnectionsFixture.pc("Office PC", state: .offline(lastSeen: nil)),
            ConnectionsFixture.pc("Den PC", state: .needsPairing)
        ]))
        let cards = try XCTUnwrap(list.paired?.cards)
        XCTAssertEqual(cards.map(\.page), [.pcDetail(id: "Living Room PC"), .pcDetail(id: "Office PC"), .pcDetail(id: "Den PC")])
        XCTAssertEqual(cards[1].actionsBar.map(\.action), [.connect(id: "Office PC")])
        XCTAssertEqual(cards[2].actionsBar.map(\.action), [.pair(serverId: "Den PC")])
    }

    /// A satellite that never advertised a name is known by its address.
    func testANamelessPCIsKnownByItsAddress() {
        let pc = ConnectionFact(id: "wifi:192.168.1.50:9876", name: "", address: "192.168.1.50", kind: .satellite, state: .needsPairing)
        XCTAssertEqual(connectionTitle(pc), "192.168.1.50")
        XCTAssertEqual(connectionRow(pc, now: FactsFixture.now).name, "192.168.1.50")
        XCTAssertEqual(connectionTitle(ConnectionsFixture.pc("Den PC", state: .needsPairing)), "Den PC")
    }

    /// The fleet's ladder has a Bluetooth rung, Android's own gamepad layer;
    /// no PC on iOS is one, and it would draw as the client's own wire.
    func testEachKindOfPCHasItsGlyph() {
        XCTAssertEqual(connectionSymbol(.satellite), satelliteSymbol)
        XCTAssertEqual(connectionSymbol(.moonlight), "desktopcomputer")
        XCTAssertEqual(connectionSymbol(.bluetooth), satelliteSymbol)
    }

    // MARK: - Every step of a link, on its row

    /// A PC being reached for spins, says so, and carries no button; its
    /// menu and leading swipe offer Cancel.
    func testAPCBeingReachedForSpinsAndOffersCancel() {
        let row = connectionRow(ConnectionsFixture.pc("Office PC", state: .connecting), now: FactsFixture.now, paired: true)
        XCTAssertEqual(row.line, "Connecting…")
        XCTAssertEqual(row.mark, .busy)
        XCTAssertNil(row.button)
        let cancel = RowActionItem(
            action: ConnectionRowAction.cancel(id: "Office PC"),
            title: "Cancel",
            symbol: "xmark",
            destructive: false
        )
        XCTAssertEqual(row.actions, ConnectionItems.paired([cancel], "Office PC"))
    }

    /// A PC that stopped responding says so with its pads in the error
    /// colour and offers Reconnect and Disconnect in Group 2 (`D-49`).
    func testAPCThatStoppedRespondingOffersReconnectAndDisconnect() {
        let row = connectionRow(
            ConnectionsFixture.pc("Living Room PC", state: .unsteady(latencyMs: 40, controllers: 2)),
            now: FactsFixture.now,
            paired: true
        )
        XCTAssertEqual(row.line, "Stopped responding · 2 controllers")
        XCTAssertEqual(row.mark, .dot(DishTheme.error))
        XCTAssertEqual(row.button, ConnectionRowButton(title: "Reconnect", action: .reconnect(id: "Living Room PC")))
        let reconnect = RowActionItem(
            action: ConnectionRowAction.reconnect(id: "Living Room PC"),
            title: "Reconnect",
            symbol: RowActionSymbol.connect,
            destructive: false
        )
        XCTAssertEqual(
            row.actions,
            ConnectionItems.paired([reconnect, ConnectionItems.disconnect("Living Room PC")], "Living Room PC")
        )
    }

    /// The person's last attempt that failed is worded on the row in the
    /// error colour, over the state, with Connect to try again.
    func testAFailedAttemptIsWordedOnTheRowWithConnectToTryAgain() {
        let failed = ConnectionFact(
            id: "Office PC",
            name: "Office PC",
            address: "192.168.1.40",
            kind: .satellite,
            state: .offline(lastSeen: nil),
            notice: .unreachable(detail: "timed out")
        )
        let row = connectionRow(failed, now: FactsFixture.now, paired: true)
        XCTAssertEqual(row.line, "Couldn’t reach Office PC. Make sure it’s on and on your network.")
        XCTAssertEqual(row.lineColor, DishTheme.error)
        XCTAssertEqual(row.mark, .dot(DishTheme.error))
        XCTAssertEqual(row.button, ConnectionRowButton(title: "Connect", action: .connect(id: "Office PC")))
        let revoked = ConnectionFact(
            id: "Den PC",
            name: "Den PC",
            address: "192.168.1.41",
            kind: .satellite,
            state: .needsPairing,
            notice: .repairNeeded
        )
        let repair = connectionRow(revoked, now: FactsFixture.now, paired: true)
        XCTAssertEqual(repair.line, "This satellite no longer recognizes this device. Re-pair needed.")
        XCTAssertEqual(repair.button, ConnectionRowButton(title: "Pair", action: .pair(serverId: "Den PC")))
    }

    /// A PC typed by its address reads connecting on the found rows while
    /// the pool reaches for it, with Pair kept for when it answers.
    func testATypedPCBeingReachedForSpinsAmongTheFound() throws {
        let typed = ConnectionFact(id: "wifi:192.168.1.50:9876", name: "", address: "192.168.1.50", kind: .satellite, state: .connecting)
        let list = try ConnectionsFixture.list(FactsFixture.shell(found: [typed]))
        let card = try XCTUnwrap(list.found?.cards.first)
        XCTAssertEqual(card.statusText, "Connecting…")
        XCTAssertEqual(card.mark, .busy)
    }
}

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
