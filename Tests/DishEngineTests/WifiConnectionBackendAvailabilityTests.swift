// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// End-to-end idle-bus backend availability tests against FakeSatellite:
// capabilities propagation into WifiConnection / HostSessionFacts, macOS stub
// "none", missing driver, legacy satellites omitting `backend`, live bus crash,
// `.backendUnavailable` apply overrides/healing, and raw BundleAck preservation.

import DishCore
import XCTest
@testable import DishEngine

@MainActor
final class WifiConnectionBackendAvailabilityTests: XCTestCase {

    private var satellite: FakeSatellite!
    private var ports: FakeSatellite.Ports!
    private var defaults: UserDefaults!
    private var defaultsName: String!
    private var store: ConnectionStore!
    private var manager: WifiConnectionManager!

    override func setUp() async throws {
        try await super.setUp()
        satellite = try FakeSatellite()
        ports = try satellite.start()
        try satellite.requireHTTPSTransport()
        defaultsName = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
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
        defaults.removePersistentDomain(forName: defaultsName)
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
        let healed = await waitUntil { self.satellite.appliedControllers.count == 1 }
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
}
