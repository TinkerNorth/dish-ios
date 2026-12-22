// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

@MainActor
final class WifiConnectionBackendAvailabilityTests: XCTestCase {

    private var satellite: FakeSatellite!
    private var ports: FakeSatellite.Ports!
    private var store: ConnectionStore!
    private var manager: WifiConnectionManager!

    override func setUp() async throws {
        try await super.setUp()
        satellite = try FakeSatellite()
        ports = try satellite.start()
        try satellite.requireHTTPSTransport()
        let defaults = try TestDefaults.fresh(self)
        store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil))
        manager = WifiConnectionManager(store: store, deviceName: testDeviceName)
        let keyHex = String(repeating: "1f", count: 32)
        satellite.pairingKeyHex = keyHex
        store.setSharedKey(keyHex, for: server.id)
    }

    override func tearDown() async throws {
        for id in manager.connections.keys {
            manager.disconnect(id: id)
        }
        satellite.stop()
        try await super.tearDown()
    }

    private var server: DiscoveredServer {
        DiscoveredServer(
            name: "Fake",
            ip: "127.0.0.1",
            udpPort: Int(ports.udp),
            pairPort: Int(ports.rest),
            httpPort: Int(ports.rest),
            machineId: satellite.machineId
        )
    }

    private func waitUntil(timeout: TimeInterval = 8, _ predicate: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() {
                return true
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return predicate()
    }

    private func connectAndAwaitLive() async throws -> WifiConnection {
        manager.connect(to: server)
        let live = await waitUntil { self.manager.get(self.server.id)?.state == .live }
        XCTAssertTrue(live, "session must reach live")
        return try XCTUnwrap(manager.get(server.id))
    }

    func testIdleHealthyHostReportsIdleInSessionFactsAndPreservesRawBundleAck() async throws {
        satellite.ackBackendAvailableOverride = false
        satellite.ackCountOverride = 0

        let conn = try await connectAndAwaitLive()
        let receivedAck = await waitUntil { conn.lastHeartbeatAck != nil }
        XCTAssertTrue(receivedAck)

        let facts = hostSessionFacts(of: conn)
        XCTAssertEqual(facts.capabilitiesBackendAvailable, true)
        XCTAssertEqual(facts.backendAvailable, false)
        XCTAssertEqual(facts.activeControllers, 0)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .idle
        )
        XCTAssertFalse(isSatelliteBackendUnavailable(
            capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable,
            ackBackendAvailable: facts.backendAvailable,
            ackActiveControllers: facts.activeControllers
        ))

        let bundle = try XCTUnwrap(satelliteSessionBundle(of: conn, records: [:], slugs: [:]))
        XCTAssertEqual(bundle.ack?.backendAvailable, false)
        XCTAssertEqual(bundle.ack?.activeControllers, 0)
    }

    func testMissingDriverAndMacOSStubMarkSessionUnavailable() async throws {
        satellite.capabilitiesBackend = .present(id: "none", supported: false, available: false, errorCode: "NOT_ENTITLED")
        satellite.ackBackendAvailableOverride = false
        satellite.ackCountOverride = 0

        let conn = try await connectAndAwaitLive()
        let receivedAck = await waitUntil { conn.lastHeartbeatAck != nil }
        XCTAssertTrue(receivedAck)

        let facts = hostSessionFacts(of: conn)
        XCTAssertEqual(facts.capabilitiesBackendAvailable, false)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .unavailable
        )
        XCTAssertTrue(isSatelliteBackendUnavailable(
            capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable,
            ackBackendAvailable: facts.backendAvailable,
            ackActiveControllers: facts.activeControllers
        ))
    }

    func testLiveBusCrashWithActiveControllerMarksUnavailable() async throws {
        satellite.ackBackendAvailableOverride = false
        satellite.ackCountOverride = 1

        let conn = try await connectAndAwaitLive()
        let receivedAck = await waitUntil { conn.lastHeartbeatAck != nil }
        XCTAssertTrue(receivedAck)

        let facts = hostSessionFacts(of: conn)
        XCTAssertEqual(facts.capabilitiesBackendAvailable, true)
        XCTAssertEqual(facts.backendAvailable, false)
        XCTAssertEqual(facts.activeControllers, 1)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .unavailable
        )
        XCTAssertTrue(isSatelliteBackendUnavailable(
            capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable,
            ackBackendAvailable: facts.backendAvailable,
            ackActiveControllers: facts.activeControllers
        ))
    }

    func testLegacySatelliteOmittingBackendCapabilitiesReadsIdleWhenZeroActive() async throws {
        satellite.capabilitiesBackend = .omitted
        satellite.ackBackendAvailableOverride = false
        satellite.ackCountOverride = 0

        let conn = try await connectAndAwaitLive()
        let receivedAck = await waitUntil { conn.lastHeartbeatAck != nil }
        XCTAssertTrue(receivedAck)

        let facts = hostSessionFacts(of: conn)
        XCTAssertNil(facts.capabilitiesBackendAvailable)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .idle
        )
        XCTAssertFalse(isSatelliteBackendUnavailable(
            capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable,
            ackBackendAvailable: facts.backendAvailable,
            ackActiveControllers: facts.activeControllers
        ))
    }

    func testBackendUnavailableApplyMarksConnectionUnavailableAndHealsOnSuccess() async throws {
        let conn = try await connectAndAwaitLive()
        XCTAssertEqual(conn.capabilitiesBackendAvailable, true)
        var failedSlots: [String] = []
        manager.onSlotRegistrationFailed = { failedSlots.append($0) }

        satellite.controllerApplyFailure = "backendUnavailable"
        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        let failed = await waitUntil { failedSlots == ["slot-a"] }
        XCTAssertTrue(failed)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, false)
        XCTAssertEqual(hostSessionFacts(of: conn).capabilitiesBackendAvailable, false)

        satellite.controllerApplyFailure = nil
        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        let healed = await waitUntil { conn.isSlotApplied("slot-a") && conn.capabilitiesBackendAvailable == true }
        XCTAssertTrue(healed)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, true)
    }

    func testInitialSessionPutBackendUnavailableOverridesCapabilitiesProbe() async {
        let conn = manager.pooledConnection(for: server)
        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        satellite.controllerApplyFailure = "backendUnavailable"

        manager.connect(to: server)
        let live = await waitUntil { conn.state == .live }
        XCTAssertTrue(live)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, false)
    }

    func testTeardownResetsBackendAvailabilityToMatchRestingFacts() async throws {
        satellite.capabilitiesBackend = .present(id: "vigem", supported: true, available: false, errorCode: "DRIVER_NOT_INSTALLED")
        let conn = try await connectAndAwaitLive()
        XCTAssertEqual(conn.capabilitiesBackendAvailable, false)

        manager.disconnect(id: server.id)
        XCTAssertNil(conn.probedBackendAvailable)
        XCTAssertFalse(conn.backendApplyUnavailable)
        XCTAssertNil(conn.capabilitiesBackendAvailable)
        XCTAssertEqual(
            hostSessionFacts(of: conn).capabilitiesBackendAvailable,
            HostSessionFacts.resting(id: conn.id).capabilitiesBackendAvailable
        )

        // Death-path teardown after a `.backendUnavailable` apply denial also clears both latches.
        satellite.capabilitiesBackend = .present(id: "fake", supported: true, available: true, errorCode: nil)
        let reconnected = try await connectAndAwaitLive()
        reconnected.markBackendApplyUnavailable()
        XCTAssertEqual(reconnected.capabilitiesBackendAvailable, false)
        reconnected.parkStaleAwaitingRetry()
        XCTAssertNil(reconnected.probedBackendAvailable)
        XCTAssertFalse(reconnected.backendApplyUnavailable)
        XCTAssertNil(reconnected.capabilitiesBackendAvailable)
    }

    func testMigrationDoesNotCarryStaleBackendAvailability() throws {
        let legacy = DiscoveredServer(
            name: "Legacy",
            ip: "127.0.0.1",
            udpPort: Int(ports.udp),
            pairPort: Int(ports.rest),
            httpPort: Int(ports.rest),
            machineId: ""
        )
        store.remember(legacy)
        manager.refreshRemembered()
        let oldConn = manager.pooledConnection(for: legacy)
        oldConn.setProbedBackendAvailable(false)
        oldConn.markBackendApplyUnavailable()
        XCTAssertEqual(oldConn.capabilitiesBackendAvailable, false)

        let direct = WifiConnection(id: "wifi:127.0.0.2:\(ports.udp)", server: legacy)
        direct.adoptMigratedState(from: oldConn)
        XCTAssertNil(direct.probedBackendAvailable)
        XCTAssertFalse(direct.backendApplyUnavailable)
        XCTAssertNil(direct.capabilitiesBackendAvailable)

        let newId = try XCTUnwrap(manager.updateRememberedAddress(
            id: legacy.id,
            ip: "127.0.0.2",
            httpPort: Int(ports.rest),
            pairPort: Int(ports.rest),
            udpPort: Int(ports.udp)
        ))
        let migrated = try XCTUnwrap(manager.get(newId))
        XCTAssertNil(migrated.probedBackendAvailable)
        XCTAssertFalse(migrated.backendApplyUnavailable)
        XCTAssertNil(migrated.capabilitiesBackendAvailable)
    }

    func testAsyncCapabilitiesProbeCannotClobberBackendUnavailableApplyDenial() async throws {
        let conn = try await connectAndAwaitLive()
        var failedSlots: [String] = []
        manager.onSlotRegistrationFailed = { failedSlots.append($0) }

        satellite.controllerApplyFailure = "backendUnavailable"
        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        let failed = await waitUntil { failedSlots == ["slot-a"] }
        XCTAssertTrue(failed)
        XCTAssertTrue(conn.backendApplyUnavailable)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, false)

        // A late/concurrent capabilities fetch reporting available=true must not clear the latch.
        await manager.fetchCapabilities(id: server.id, server: server)
        XCTAssertEqual(conn.probedBackendAvailable, true)
        XCTAssertTrue(conn.backendApplyUnavailable)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, false)
    }

    func testSuccessfulApplyHealsProbedUnavailableAndLatchedApplyDenial() async throws {
        // Case 1: probedBackendAvailable == false alone heals on live slot apply.
        satellite.capabilitiesBackend = .present(id: "vigem", supported: true, available: false, errorCode: "DRIVER_NOT_INSTALLED")
        let conn = try await connectAndAwaitLive()
        XCTAssertEqual(conn.probedBackendAvailable, false)
        XCTAssertFalse(conn.backendApplyUnavailable)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, false)

        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        let firstHealed = await waitUntil { conn.isSlotApplied("slot-a") && conn.capabilitiesBackendAvailable == true }
        XCTAssertTrue(firstHealed)
        XCTAssertEqual(conn.probedBackendAvailable, true)
        XCTAssertFalse(conn.backendApplyUnavailable)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, true)

        // Case 2: both probedBackendAvailable == false AND backendApplyUnavailable == true heal together.
        conn.setProbedBackendAvailable(false)
        var failedSlots: [String] = []
        manager.onSlotRegistrationFailed = { failedSlots.append($0) }
        satellite.controllerApplyFailure = "backendUnavailable"
        conn.attachSlot("slot-b", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        let denied = await waitUntil { failedSlots == ["slot-b"] }
        XCTAssertTrue(denied)
        XCTAssertEqual(conn.probedBackendAvailable, false)
        XCTAssertTrue(conn.backendApplyUnavailable)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, false)

        satellite.controllerApplyFailure = nil
        conn.attachSlot("slot-b", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        let secondHealed = await waitUntil { conn.isSlotApplied("slot-b") && conn.capabilitiesBackendAvailable == true }
        XCTAssertTrue(secondHealed)
        XCTAssertEqual(conn.probedBackendAvailable, true)
        XCTAssertFalse(conn.backendApplyUnavailable)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, true)
    }
}

extension WifiConnectionBackendAvailabilityTests {

    private func holdSlotDenial(on conn: WifiConnection) async -> Task<Void, Never> {
        conn.onTopologyChanged = nil
        satellite.holdNextResponse = .controller
        satellite.controllerApplyFailure = ProtocolConstants.hostDenyBackendUnavailable
        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        let put = Task { await self.manager.syncSlots(conn) }
        let parked = await waitUntil { self.satellite.isResponseHeld }
        XCTAssertTrue(parked)
        satellite.controllerApplyFailure = nil
        return put
    }

    func testLateSlotDenialCannotRestoreBackendStateAfterDisconnect() async throws {
        let conn = try await connectAndAwaitLive()
        let put = await holdSlotDenial(on: conn)
        manager.disconnect(id: server.id)
        XCTAssertTrue(satellite.releaseHeldResponse())
        await put.value

        XCTAssertEqual(conn.state, .idle)
        XCTAssertNil(conn.capabilitiesBackendAvailable)
    }

    func testLateSlotDenialCannotPoisonAReplacementSessionWithTheSameId() async throws {
        let conn = try await connectAndAwaitLive()
        let oldClient = try XCTUnwrap(conn.client)
        let oldId = try XCTUnwrap(conn.connectionId)
        let put = await holdSlotDenial(on: conn)
        conn.markDisconnected()
        let replacement = try await connectAndAwaitLive()
        XCTAssertTrue(conn === replacement)
        XCTAssertTrue(oldClient !== conn.client)
        XCTAssertEqual(oldId, conn.connectionId)
        XCTAssertTrue(conn.isSlotApplied("slot-a"))

        XCTAssertTrue(satellite.releaseHeldResponse())
        await put.value
        XCTAssertFalse(conn.backendApplyUnavailable)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, true)
    }

    func testLateSlotDenialDoesNotFollowAReusedControllerIndex() async throws {
        let conn = try await connectAndAwaitLive()
        let put = await holdSlotDenial(on: conn)
        let index = try XCTUnwrap(conn.controllerIndex(of: "slot-a"))
        conn.detachSlot("slot-a")
        conn.attachSlot("slot-b", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        XCTAssertEqual(conn.controllerIndex(of: "slot-b"), index)

        XCTAssertTrue(satellite.releaseHeldResponse())
        await put.value
        XCTAssertFalse(conn.backendApplyUnavailable)
    }

    func testLateRefusalCannotEndANewerApplyOfTheSamePad() async throws {
        let conn = try await connectAndAwaitLive()
        let previous = await holdSlotDenial(on: conn)
        var refused: [String] = []
        manager.onSlotRegistrationFailed = { refused.append($0) }
        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        XCTAssertTrue(satellite.releaseHeldResponse())
        await previous.value
        XCTAssertTrue(refused.isEmpty)
        XCTAssertFalse(conn.backendApplyUnavailable)
        await manager.syncSlots(conn)
        XCTAssertTrue(conn.isSlotApplied("slot-a"))
    }

    func testCapabilitiesReplyCannotRestoreAnIdleConnectionAfterDisconnect() async throws {
        let conn = try await connectAndAwaitLive()
        satellite.holdNextResponse = .capabilities
        let probe = Task { await self.manager.fetchCapabilities(id: self.server.id, server: self.server) }
        let parked = await waitUntil { self.satellite.isResponseHeld }
        XCTAssertTrue(parked)
        manager.disconnect(id: server.id)
        XCTAssertTrue(satellite.releaseHeldResponse())
        await probe.value
        XCTAssertNil(conn.capabilitiesBackendAvailable)
    }

    func testSuccessfulInitialApplyHealsAnUnavailableProbe() async {
        satellite.capabilitiesBackend = .present(id: "vigem", supported: true, available: false, errorCode: "DRIVER_NOT_INSTALLED")
        let conn = manager.pooledConnection(for: server)
        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        manager.connect(to: server)
        let live = await waitUntil { conn.state == .live }
        XCTAssertTrue(live)
        XCTAssertTrue(conn.isSlotApplied("slot-a"))
        XCTAssertEqual(conn.capabilitiesBackendAvailable, true)
    }

    func testRenewalSupersedesPendingSlotReplyOnTheSameClient() async throws {
        let conn = try await connectAndAwaitLive()
        let client = try XCTUnwrap(conn.client)
        var applied: [String] = []
        manager.onSlotApplied = { _, slot in applied.append(slot) }
        let put = await holdSlotDenial(on: conn)
        await manager.rekeySession(conn)
        XCTAssertTrue(client === conn.client)
        XCTAssertTrue(satellite.releaseHeldResponse())
        await put.value
        XCTAssertFalse(conn.backendApplyUnavailable)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, true)
        XCTAssertTrue(conn.isSlotApplied("slot-a"))
        XCTAssertEqual(applied, ["slot-a"])
        await manager.rekeySession(conn)
        XCTAssertEqual(applied, ["slot-a"])
    }

    func testRenewalCompletesAnEditOfAnAlreadyAppliedSlotOnce() async throws {
        let conn = manager.pooledConnection(for: server)
        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        let live = try await connectAndAwaitLive()
        XCTAssertTrue(live.isSlotApplied("slot-a"))
        let put = await holdSlotDenial(on: live)
        var applied: [String] = []
        manager.onSlotApplied = { _, slot in applied.append(slot) }
        await manager.rekeySession(live)
        XCTAssertTrue(satellite.releaseHeldResponse())
        await put.value
        XCTAssertEqual(applied, ["slot-a"])
    }

    func testRenewalRefusalEndsThePendingRegistration() async throws {
        let conn = try await connectAndAwaitLive()
        let put = await holdSlotDenial(on: conn)
        satellite.controllerApplyFailure = ProtocolConstants.hostDenyBackendUnavailable
        var denied: [String] = []
        manager.onSlotRegistrationFailed = { slot in denied.append(slot) }
        await manager.rekeySession(conn)
        XCTAssertTrue(satellite.releaseHeldResponse())
        await put.value
        XCTAssertEqual(denied, ["slot-a"])
        XCTAssertTrue(conn.backendApplyUnavailable)
    }

    private func holdOpeningDenial(on conn: WifiConnection) async -> Task<Void, Never> {
        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        conn.markConnecting()
        satellite.holdNextResponse = .session
        satellite.controllerApplyFailure = ProtocolConstants.hostDenyBackendUnavailable
        let opening = Task { await self.manager.openSession(conn: conn, server: self.server, intent: .retryAfterDeath) }
        let parked = await waitUntil { self.satellite.isResponseHeld }
        XCTAssertTrue(parked)
        satellite.controllerApplyFailure = nil
        return opening
    }

    func testOpeningDenialDoesNotFollowAReusedIndex() async {
        let conn = manager.pooledConnection(for: server)
        conn.onTopologyChanged = nil
        let opening = await holdOpeningDenial(on: conn)
        conn.detachSlot("slot-a")
        conn.attachSlot("slot-b", controllerType: 0, capabilities: .none, emulateAs: .xboxWireless)
        XCTAssertTrue(satellite.releaseHeldResponse())
        await opening.value
        XCTAssertEqual(conn.state, .live)
        XCTAssertFalse(conn.backendApplyUnavailable)
        XCTAssertNil(conn.slotTable.slots["slot-b"]?.lastApply)
    }

    func testSupersededOpenCannotReportAnOldSlotFailureToTheNewSession() async throws {
        let conn = manager.pooledConnection(for: server)
        let opening = await holdOpeningDenial(on: conn)
        conn.markDisconnected()
        let current = try await connectAndAwaitLive()
        let client = try XCTUnwrap(current.client)
        XCTAssertTrue(satellite.releaseHeldResponse())
        await opening.value
        XCTAssertTrue(conn.client === client)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, true)
        XCTAssertFalse(conn.backendApplyUnavailable)
    }
}
