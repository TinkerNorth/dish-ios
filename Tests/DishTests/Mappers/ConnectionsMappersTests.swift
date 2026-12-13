// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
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

/// The menu and swipe items the row tests expect.
private enum ConnectionItems {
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

    static func forget(_ id: String) -> RowActionItem<ConnectionRowAction> {
        RowActionItem(action: .forget(id: id), title: "Forget This PC", symbol: RowActionSymbol.forget, destructive: true)
    }

    /// A paired PC's menu: its first action, Re-pair, then Forget This PC;
    /// the first also under a leading swipe, Forget under a trailing one.
    static func paired(_ first: RowActionItem<ConnectionRowAction>, _ id: String) -> RowActionsState<ConnectionRowAction> {
        RowActionsState(
            menu: [.item(first), .item(repair(id)), .item(forget(id))],
            leading: [first],
            trailing: [forget(id)]
        )
    }
}

/// The Connections tab (D1, D3).
final class ConnectionsMappersTests: XCTestCase {

    func testThePageIsTitledAndItsToolbarAddsAPCByAddress() {
        let state = connectionsPageState(facts: FactsFixture.shell().connectionsFacts, settingsURL: nil)
        XCTAssertEqual(state.title, "Connections")
        XCTAssertEqual(state.add, "Add a PC by address")
        XCTAssertEqual(state.scan, "Scan", "beside the list on an iPad, where a pull does not reach the refresh")
    }

    func testWithLocalNetworkDeniedThePageExplainsAndOpensSettings() {
        let state = ConnectionsFixture.page(FactsFixture.shell(
            paired: [ConnectionsFixture.pc("Office PC", state: .needsPairing)],
            localNetwork: .denied
        ))
        let denied = NetworkDeniedState(
            title: "Dish can’t see your network",
            body: "Local Network is off for Dish, so it can’t find Satellite or send input to your PC. "
                + "Turn it on and Dish picks up where it left off.",
            openSettings: "Open Settings",
            settingsURL: ConnectionsFixture.settings,
            caption: "Settings › Dish › Local Network"
        )
        XCTAssertEqual(state, .denied(denied))
    }

    func testWithNothingPairedOrFoundThePageSaysNoPCsYet() {
        let state = ConnectionsFixture.page(FactsFixture.shell())
        XCTAssertEqual(state, .empty(title: "No PCs yet", body: "Run Satellite on a PC on this Wi‑Fi and it shows up here."))
        XCTAssertEqual(ConnectionsFixture.page(FactsFixture.shell(localNetwork: .allowed)), state)
    }

    func testWhileScanningTheFoundSectionShowsEvenWithNothingFoundYet() throws {
        let list = try ConnectionsFixture.list(FactsFixture.shell(scanning: true))
        XCTAssertNil(list.paired)
        XCTAssertEqual(list.found, FoundSectionState(title: "Found on your Wi‑Fi", searching: "Searching", rows: [], cards: []))
        XCTAssertEqual(list.moonlightTitle, "Moonlight hosts")
        XCTAssertEqual(list.moonlightHint, "Sunshine, Apollo or Wolf. Input only.")
        XCTAssertEqual(
            list.footnote,
            "Satellite is the fastest path. A Moonlight host works without installing anything new, at a little more latency."
        )
    }

    func testPairedPCsAreWordedByTheirState() throws {
        let list = try ConnectionsFixture.list(FactsFixture.shell(paired: [
            ConnectionsFixture.pc("Living Room PC", state: .online(latencyMs: 4, controllers: 3)),
            ConnectionsFixture.pc("Office PC", state: .offline(lastSeen: ConnectionsFixture.yesterday)),
            ConnectionsFixture.pc("Attic PC", kind: .moonlight, state: .offline(lastSeen: nil))
        ]))
        XCTAssertEqual(list.paired?.title, "Paired")
        XCTAssertEqual(list.paired?.rows.map(\.line), ["Online · 4 ms · 3 controllers", "Offline · seen yesterday", "Offline"])
        XCTAssertEqual(list.paired?.rows.map(\.mark), [.dot(DishTheme.success), .dot(DishTheme.muted), .dot(DishTheme.muted)])
        XCTAssertEqual(list.paired?.rows.map(\.lineColor), [DishTheme.muted, DishTheme.muted, DishTheme.muted])
        XCTAssertEqual(
            list.paired?.rows.map(\.symbol),
            ["antenna.radiowaves.left.and.right", "antenna.radiowaves.left.and.right", "desktopcomputer"]
        )
        XCTAssertNil(list.found, "not scanning and nothing found")
    }

    func testAFoundPCThatNeedsPairingShowsItsAddressAndOffersPair() throws {
        let list = try ConnectionsFixture.list(FactsFixture.shell(found: [ConnectionsFixture.pc("Den PC", state: .needsPairing)]))
        let pair = ConnectionItems.pair("Den PC")
        let row = ConnectionRowState(
            id: "Den PC",
            symbol: "antenna.radiowaves.left.and.right",
            name: "Den PC",
            line: "Needs pairing · 192.168.1.40",
            lineColor: DishTheme.muted,
            mark: .dot(DishTheme.warning),
            button: ConnectionRowButton(title: "Pair", action: .pair(serverId: "Den PC")),
            page: nil,
            actions: RowActionsState(menu: [.item(pair)], leading: [pair], trailing: []),
            forget: nil
        )
        XCTAssertEqual(list.found?.title, "Found on your Wi‑Fi")
        XCTAssertNil(list.found?.searching)
        XCTAssertEqual(list.found?.rows, [row])
        XCTAssertEqual(list.found?.cards.map(\.id), ["Den PC"])
    }

    /// A PC typed by its address has no name until it is paired: its row is
    /// titled by the address and offers Pair like any found PC.
    func testAFoundPCWithNoNameIsTitledByItsAddress() throws {
        let typed = ConnectionFact(id: "wifi:192.168.1.50:9876", name: "", address: "192.168.1.50", kind: .satellite, state: .needsPairing)
        let list = try ConnectionsFixture.list(FactsFixture.shell(found: [typed]))
        let row = try XCTUnwrap(list.found?.rows.first)
        XCTAssertEqual(row.name, "192.168.1.50")
        XCTAssertEqual(row.button, ConnectionRowButton(title: "Pair", action: .pair(serverId: "wifi:192.168.1.50:9876")))
    }

    /// A paired row opens its PC's page; one that is offline offers Connect
    /// and one whose key the PC revoked offers Pair.
    func testPairedRowsOpenTheirPageAndOfferConnectOrPair() throws {
        let list = try ConnectionsFixture.list(FactsFixture.shell(paired: [
            ConnectionsFixture.pc("Living Room PC", state: .online(latencyMs: 4, controllers: 3)),
            ConnectionsFixture.pc("Office PC", state: .offline(lastSeen: nil)),
            ConnectionsFixture.pc("Den PC", state: .needsPairing)
        ]))
        let rows = try XCTUnwrap(list.paired?.rows)
        XCTAssertEqual(rows.map(\.page), [.pcDetail(id: "Living Room PC"), .pcDetail(id: "Office PC"), .pcDetail(id: "Den PC")])
        XCTAssertEqual(rows.map(\.button), [
            nil,
            ConnectionRowButton(title: "Connect", action: .connect(id: "Office PC")),
            ConnectionRowButton(title: "Pair", action: .pair(serverId: "Den PC"))
        ])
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
        XCTAssertEqual(row.actions, ConnectionItems.paired(cancel, "Office PC"))
    }

    /// A PC that stopped responding says so with its pads in the error
    /// colour and offers Reconnect, on the row and under the leading swipe.
    func testAPCThatStoppedRespondingOffersReconnect() {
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
        XCTAssertEqual(row.actions, ConnectionItems.paired(reconnect, "Living Room PC"))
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
        let row = try XCTUnwrap(list.found?.rows.first)
        XCTAssertEqual(row.line, "Connecting…")
        XCTAssertEqual(row.mark, .busy)
        XCTAssertNil(row.button)
    }

    // MARK: - The long-press menu and the swipes

    func testAnOnlinePairedRowOffersDisconnectRepairAndForget() {
        let row = connectionRow(
            ConnectionsFixture.pc("Living Room PC", state: .online(latencyMs: 4, controllers: 1)),
            now: FactsFixture.now,
            paired: true
        )
        XCTAssertEqual(row.actions, ConnectionItems.paired(ConnectionItems.disconnect("Living Room PC"), "Living Room PC"))
    }

    func testARestingPairedRowOffersConnectFirst() {
        let row = connectionRow(ConnectionsFixture.pc("Office PC", state: .offline(lastSeen: nil)), now: FactsFixture.now, paired: true)
        XCTAssertEqual(row.actions, ConnectionItems.paired(ConnectionItems.connect("Office PC"), "Office PC"))
    }

    /// A paired PC that revoked its key offers Re-pair, as its page does.
    func testARevokedPairedRowOffersRepairAndForget() {
        let row = connectionRow(ConnectionsFixture.pc("Den PC", state: .needsPairing), now: FactsFixture.now, paired: true)
        let repair = ConnectionItems.repair("Den PC")
        let forget = ConnectionItems.forget("Den PC")
        XCTAssertEqual(row.actions, RowActionsState(menu: [.item(repair), .item(forget)], leading: [repair], trailing: [forget]))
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
