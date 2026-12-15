// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// ConnectionHub summary/binding invariants: the rows follow the pool on
// every read (a forgotten resting satellite disappears at once), a
// satellite carries up to
// four pads on the lowest free controller indices, and a slot bound
// elsewhere lets its prior satellite go so no connection is left believing
// it owns a pad the binding table gave away.

import Observation
import XCTest
@testable import DishEngine

@MainActor
final class ConnectionHubTests: XCTestCase {

    private var defaults: UserDefaults!
    private var defaultsName: String!
    private var store: ConnectionStore!
    private var wifi: WifiConnectionManager!
    private var hub: ConnectionHub!

    override func setUp() async throws {
        try await super.setUp()
        defaultsName = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
        store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil))
        wifi = WifiConnectionManager(store: store, deviceName: testDeviceName)
        hub = ConnectionHub(wifi: wifi)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: defaultsName)
        try await super.tearDown()
    }

    /// The store remembers the satellite and the manager's mirror follows,
    /// as a session's grant does it.
    private func remember(_ sat: DiscoveredServer) {
        store.remember(sat)
        wifi.refreshRemembered()
    }

    private func server(_ suffix: String) -> DiscoveredServer {
        DiscoveredServer(
            name: "Sat-\(suffix)",
            ip: "192.0.2.\(suffix)",
            udpPort: 9876,
            machineId: "sat-\(suffix)"
        )
    }

    // MARK: - A row is data

    func testARememberedSatellitesRowCarriesItsNameAddressAndPortUnworded() {
        let sat = server("13")
        remember(sat)
        wifi.register(WifiConnection(id: sat.id, server: sat, tickIntervalNs: .max))
        let row = hub.connections.first
        XCTAssertEqual(row?.name, "Sat-13")
        XCTAssertEqual(row?.address, "192.0.2.13")
        XCTAssertEqual(row?.udpPort, 9876)
    }

    func testRowsAreOrderedByNameWithAnUnnamedSatelliteByItsAddress() {
        let named = server("14")
        let unnamed = DiscoveredServer(name: "", ip: "192.0.2.1", udpPort: 9876, machineId: "sat-unnamed")
        remember(named)
        remember(unnamed)
        wifi.register(WifiConnection(id: named.id, server: named, tickIntervalNs: .max))
        wifi.register(WifiConnection(id: unnamed.id, server: unnamed, tickIntervalNs: .max))
        XCTAssertEqual(hub.connections.map(\.recordName), ["192.0.2.1", "Sat-14"])
    }

    // MARK: - Forget removes the row synchronously (emitted-pool rebuild)

    func testForgetIdleRememberedSatelliteRemovesRowSynchronously() {
        let sat = server("10")
        remember(sat)
        wifi.register(WifiConnection(id: sat.id, server: sat, tickIntervalNs: .max))
        XCTAssertEqual(hub.connections.map(\.id), [sat.id])

        wifi.forget(id: sat.id)

        // A resting (idle, non-stale) row produces NO later hub-visible
        // emission after forget — the pool change itself must remove it.
        XCTAssertTrue(
            hub.connections.isEmpty,
            "forgotten satellite must not linger as a ghost Offline row"
        )
    }

    func testForgetOneOfTwoSatellitesKeepsTheOther() {
        let alpha = server("11")
        let beta = server("12")
        remember(alpha)
        remember(beta)
        wifi.register(WifiConnection(id: alpha.id, server: alpha, tickIntervalNs: .max))
        wifi.register(WifiConnection(id: beta.id, server: beta, tickIntervalNs: .max))
        XCTAssertEqual(Set(hub.connections.map(\.id)), [alpha.id, beta.id])

        wifi.forget(id: alpha.id)

        XCTAssertEqual(hub.connections.map(\.id), [beta.id])
    }

    // MARK: - Up to four pads per satellite

    @discardableResult
    private func pooled(_ sat: DiscoveredServer) -> WifiConnection {
        let conn = WifiConnection(id: sat.id, server: sat, tickIntervalNs: .max)
        wifi.register(conn)
        return conn
    }

    @discardableResult
    private func bind(_ slotId: String, to sat: DiscoveredServer) -> Bool {
        hub.bind(slotId: slotId, connectionId: sat.id, capabilities: .none, emulateAs: .xboxWireless)
    }

    func testASatelliteRespectsReportedSlotCapAndSupportsUpToSixteenDynamicSlots() {
        let sat4 = server("20")
        let conn4 = pooled(sat4)
        conn4.setMaxControllers(4)
        for slotId in ["a", "b", "c", "d"] {
            XCTAssertTrue(bind(slotId, to: sat4))
        }
        XCTAssertEqual(["a", "b", "c", "d"].map(conn4.controllerIndex(of:)), [0, 1, 2, 3])
        XCTAssertEqual(hub.summary(sat4.id)?.boundSlotIds, ["a", "b", "c", "d"])
        XCTAssertEqual(hub.summary(sat4.id)?.hasRoomForAnotherSlot, false)

        XCTAssertFalse(bind("e", to: sat4), "a fifth pad is refused when server cap is 4")
        XCTAssertNil(hub.bindings["e"])
        XCTAssertNil(conn4.controllerIndex(of: "e"))
        XCTAssertEqual(conn4.boundSlotIds.count, 4, "nobody was evicted")

        let sat16 = server("20b")
        let conn16 = pooled(sat16)
        let sixteen = (0 ..< 16).map { "s\($0)" }
        for slotId in sixteen {
            XCTAssertTrue(bind(slotId, to: sat16))
        }
        XCTAssertEqual(sixteen.map(conn16.controllerIndex(of:)), Array(0 ..< 16))
        XCTAssertEqual(hub.summary(sat16.id)?.hasRoomForAnotherSlot, false)
        XCTAssertFalse(bind("s16", to: sat16), "a 17th pad is refused at the 16-slot dynamic cap")
    }

    func testUnbindingFreesTheIndexAndTheNextPadTakesTheLowestFreeOne() {
        let sat = server("21")
        let conn = pooled(sat)
        for slotId in ["a", "b", "c"] {
            bind(slotId, to: sat)
        }
        hub.unbind(slotId: "b")
        XCTAssertNil(conn.controllerIndex(of: "b"))
        XCTAssertEqual(conn.controllerIndex(of: "c"), 2, "a bound pad keeps its index")
        bind("d", to: sat)
        XCTAssertEqual(conn.controllerIndex(of: "d"), 1, "the freed index is reused first")
        XCTAssertEqual(hub.summary(sat.id)?.boundSlotIds, ["a", "d", "c"], "the row lists the pads in index order")
    }

    func testRebindingAPadItsSatelliteCarriesKeepsItsIndex() {
        let sat = server("22")
        let conn = pooled(sat)
        bind("a", to: sat)
        bind("b", to: sat)
        XCTAssertTrue(bind("b", to: sat))
        XCTAssertEqual(conn.controllerIndex(of: "b"), 1)
        XCTAssertEqual(conn.boundSlotIds, ["a", "b"])
    }

    func testAFullSatelliteStillTakesBackAPadItCarries() {
        let sat = server("23")
        pooled(sat)
        for slotId in ["a", "b", "c", "d"] {
            bind(slotId, to: sat)
        }
        XCTAssertTrue(bind("d", to: sat), "the cap counts the other pads")
    }

    func testBindingASlotElsewhereLetsItsPriorSatelliteGo() {
        let alpha = server("24")
        let beta = server("25")
        let connAlpha = pooled(alpha)
        let connBeta = pooled(beta)
        bind("a", to: alpha)
        bind("b", to: alpha)

        // Rebinding the SLOT to another satellite must detach it from the
        // first one too, or the first keeps advertising a descriptor for a
        // pad it no longer owns (zombie pad).
        bind("a", to: beta)

        XCTAssertEqual(hub.bindings, ["a": beta.id, "b": alpha.id])
        XCTAssertEqual(connBeta.boundSlotIds, ["a"])
        XCTAssertEqual(connAlpha.boundSlotIds, ["b"], "the slot's prior satellite let go of that pad alone")
    }

    func testThePadsRouteIsKnownTheMomentTheBindingPublishes() {
        let sat = server("26")
        let conn = pooled(sat)
        var indexAtPublish: Int?
        withObservationTracking {
            _ = hub.bindings
        } onChange: {
            MainActor.assumeIsolated { indexAtPublish = conn.controllerIndex(of: "a") }
        }
        bind("a", to: sat)
        XCTAssertEqual(indexAtPublish, 0, "the satellite took the pad before the table published")
    }

    // MARK: - Bound-slot type defaults to the catalog's first offered type

    private func catalog(firstId: Int, slug: String) throws -> CatalogDTO {
        let json = """
        {"controllerTypes":[{"id":\(firstId),"slug":"\(slug)",
          "features":{"rumble":{"supported":true}}}]}
        """
        return try JSONDecoder().decode(CatalogDTO.self, from: Data(json.utf8))
    }

    /// A pick the catalog does not emulate takes its first offered type.
    func testBindDefaultsToCatalogFirstType() throws {
        let sat = server("30")
        let conn = WifiConnection(id: sat.id, server: sat, tickIntervalNs: .max)
        wifi.register(conn)
        try wifi.cacheCatalog(catalog(firstId: 1, slug: "ds4"), for: sat.id)

        hub.bind(slotId: "slot-a", connectionId: sat.id, capabilities: .none, emulateAs: .xboxWireless)

        // A ds4-first satellite (e.g. a Mac host) → the bound descriptor
        // carries type 1, not the legacy hardcoded 0.
        XCTAssertEqual(conn.descriptor(for: "slot-a")?.type, 1)
    }

    func testBindHonoursCatalogFirstTypeWhenXbox() throws {
        let sat = server("31")
        let conn = WifiConnection(id: sat.id, server: sat, tickIntervalNs: .max)
        wifi.register(conn)
        try wifi.cacheCatalog(catalog(firstId: 0, slug: "xbox360"), for: sat.id)

        hub.bind(slotId: "slot-a", connectionId: sat.id, capabilities: .none, emulateAs: .xboxWireless)

        XCTAssertEqual(conn.descriptor(for: "slot-a")?.type, 0)
    }

    func testBindFallsBackToTypeZeroWithoutCatalog() {
        let sat = server("32")
        let conn = WifiConnection(id: sat.id, server: sat, tickIntervalNs: .max)
        wifi.register(conn)

        // No catalog fetched (older / unreachable satellite): the prior
        // behavior — type 0 — stands so nothing regresses.
        hub.bind(slotId: "slot-a", connectionId: sat.id, capabilities: .none, emulateAs: .xboxWireless)

        XCTAssertEqual(conn.descriptor(for: "slot-a")?.type, 0)
    }

    func testEmptyCatalogIsIgnoredAndFallsBack() {
        let sat = server("33")
        let conn = WifiConnection(id: sat.id, server: sat, tickIntervalNs: .max)
        wifi.register(conn)
        wifi.cacheCatalog(CatalogDTO(), for: sat.id) // empty → not cached

        hub.bind(slotId: "slot-a", connectionId: sat.id, capabilities: .none, emulateAs: .xboxWireless)

        XCTAssertEqual(conn.descriptor(for: "slot-a")?.type, 0)
    }
}
