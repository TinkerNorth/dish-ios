// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import XCTest
@testable import DishEngine

/// Pins the pure Satellite + Moonlight link-state truth tables (`X-11`),
/// persisted refusal survival across restarts, D1/D2/D3/D4 behaviors, and
/// no-key vs refusal separation.
@MainActor
final class HostLinkStateTests: XCTestCase {

    func testSatelliteLinkStateTableCoversEverySessionGapAndDiscoveryBranch() {
        XCTAssertEqual(
            HostLinkState.satellite(session: .live, gap: nil, discovered: false),
            HostLinkVerdict(live: .connected, record: .paired)
        )
        XCTAssertEqual(
            HostLinkState.satellite(session: .linking, gap: .noKey(answered: true), discovered: true),
            HostLinkVerdict(live: .connecting, record: .unpaired)
        )
        XCTAssertEqual(
            HostLinkState.satellite(session: .faltering, gap: nil, discovered: true),
            HostLinkVerdict(live: .unstable, record: .paired)
        )
        XCTAssertEqual(
            HostLinkState.satellite(session: .stale, gap: nil, discovered: false),
            HostLinkVerdict(live: .unstable, record: .paired)
        )
        XCTAssertEqual(
            HostLinkState.satellite(session: nil, gap: .refused, discovered: true),
            HostLinkVerdict(live: .stale, record: .refused)
        )
        XCTAssertEqual(
            HostLinkState.satellite(session: .idle, gap: .refused, discovered: false),
            HostLinkVerdict(live: .stale, record: .refused)
        )
        XCTAssertEqual(
            HostLinkState.satellite(session: nil, gap: .noKey(answered: false), discovered: true),
            HostLinkVerdict(live: .found, record: .unpaired)
        )
        XCTAssertEqual(
            HostLinkState.satellite(session: nil, gap: .noKey(answered: true), discovered: false),
            HostLinkVerdict(live: .found, record: .unpaired)
        )
        XCTAssertEqual(
            HostLinkState.satellite(session: nil, gap: .noKey(answered: false), discovered: false),
            HostLinkVerdict(live: .saved, record: .unpaired)
        )
        XCTAssertEqual(
            HostLinkState.satellite(session: nil, gap: nil, discovered: true),
            HostLinkVerdict(live: .ready, record: .paired)
        )
        XCTAssertEqual(
            HostLinkState.satellite(session: nil, gap: nil, discovered: false),
            HostLinkVerdict(live: .saved, record: .paired)
        )
    }

    func testMoonlightLinkStateTableSeparatesRefusedFromUnpairedAcrossPhases() {
        XCTAssertEqual(
            HostLinkState.moonlight(phase: .streaming, paired: true, refused: false, verified: false, discovered: false),
            HostLinkVerdict(live: .connected, record: .paired)
        )
        XCTAssertEqual(
            HostLinkState.moonlight(phase: .checkingInfo, paired: false, refused: false, verified: false, discovered: true),
            HostLinkVerdict(live: .connecting, record: .unpaired)
        )
        XCTAssertEqual(
            HostLinkState.moonlight(phase: .failed(.dropped), paired: true, refused: false, verified: true, discovered: true),
            HostLinkVerdict(live: .unstable, record: .paired)
        )
        XCTAssertEqual(
            HostLinkState.moonlight(phase: .failed(.trustLost), paired: true, refused: false, verified: true, discovered: true),
            HostLinkVerdict(live: .stale, record: .refused)
        )
        XCTAssertEqual(
            HostLinkState.moonlight(phase: .failed(.hostReplaced), paired: true, refused: false, verified: false, discovered: true),
            HostLinkVerdict(live: .stale, record: .refused)
        )
        XCTAssertEqual(
            HostLinkState.moonlight(phase: .failed(.notPaired), paired: false, refused: false, verified: false, discovered: true),
            HostLinkVerdict(live: .found, record: .unpaired)
        )
        XCTAssertEqual(
            HostLinkState.moonlight(phase: .idle, paired: false, refused: true, verified: false, discovered: false),
            HostLinkVerdict(live: .stale, record: .refused),
            "persisted refusal survives restarts offline as .stale/.refused"
        )
        XCTAssertEqual(
            HostLinkState.moonlight(phase: .idle, paired: false, refused: false, verified: false, discovered: true),
            HostLinkVerdict(live: .found, record: .unpaired)
        )
        XCTAssertEqual(
            HostLinkState.moonlight(phase: .idle, paired: false, refused: false, verified: false, discovered: false),
            HostLinkVerdict(live: .saved, record: .unpaired)
        )
        XCTAssertEqual(
            HostLinkState.moonlight(phase: .idle, paired: true, refused: false, verified: false, discovered: true),
            HostLinkVerdict(live: .ready, record: .paired)
        )
        XCTAssertEqual(
            HostLinkState.moonlight(phase: .idle, paired: true, refused: false, verified: false, discovered: false),
            HostLinkVerdict(live: .saved, record: .paired)
        )
    }

    func testSatelliteRefusalPersistsAcrossRestartSkipsAutoReconnectAndNeverDowngradesToNoKey() throws {
        let defaults = try TestDefaults.fresh(self)
        let desk = DiscoveredServer(name: "Desk", ip: "192.0.2.10", udpPort: 9876, machineId: "desk-1")
        let keyStore = InMemoryKeyStore()
        let store1 = ConnectionStore(defaults: defaults, keyStore: keyStore, pins: CertPins(file: nil))
        store1.remember(desk)
        let wifi1 = WifiConnectionManager(
            store: store1,
            deviceName: { "Phone" },
            discovery: WifiConnectionManager.DiscoveryPaths { WifiConnectionManager.ScanResult(mdns: [], localNetworkDenied: false) },
            makeTicker: { ManualTicker() }
        )

        wifi1.handleTerminalAuth(desk.id, loud: false)
        XCTAssertEqual(wifi1.pairingGaps[desk.id], .refused)
        wifi1.notePairingGap(.noKey(answered: true), for: desk.id)
        XCTAssertEqual(wifi1.pairingGaps[desk.id], .refused, "holding no key must never downgrade a refusal")

        // Simulated restart over the same UserDefaults restores persisted refusal.
        let store2 = ConnectionStore(defaults: defaults, keyStore: keyStore, pins: CertPins(file: nil))
        let wifi2 = WifiConnectionManager(
            store: store2,
            deviceName: { "Phone" },
            discovery: WifiConnectionManager.DiscoveryPaths { WifiConnectionManager.ScanResult(mdns: [], localNetworkDenied: false) },
            makeTicker: { ManualTicker() }
        )
        XCTAssertEqual(wifi2.pairingGaps[desk.id], .refused)
        wifi2.autoReconnectAll()
        XCTAssertNil(wifi2.connections[desk.id], "D1: refused PC must not be auto-reconnected")

        let hub = ConnectionHub(wifi: wifi2)
        XCTAssertEqual(hub.summary(desk.id)?.live, .stale)
        XCTAssertEqual(hub.summary(desk.id)?.record, .refused)

        wifi2.clearPairingGap(desk.id)
        XCTAssertTrue(store2.refusals.isEmpty)
    }

    func testUnpairedRememberedPcStaysInFoundSectionEvenWhileConnectingAndAutoReconnectMarksNoKeyNotRefused() async throws {
        let defaults = try TestDefaults.fresh(self)
        let network = TestNetwork.stack(defaults: defaults)
        let onboarding = OnboardingPreferenceStore(defaults: defaults)
        let coordinator = ConnectionsCoordinator(network: network, onboarding: onboarding, screen: ScreenSessionManager.quiet())
        let box = DiscoveredServer(name: "Living", ip: "192.0.2.20", udpPort: 9876, machineId: "living-1")
        network.wifi.store.remember(box)
        network.wifi.refreshRemembered()

        // No key stored: auto-reconnect records .noKey(answered: false), never .refused.
        network.wifi.autoReconnectAll()
        let settled = await waitUntil { network.wifi.pairingGaps[box.id] == .noKey(answered: false) }
        XCTAssertTrue(settled, "missing key on auto-reconnect is .noKey, not .refused")
        XCTAssertTrue(network.wifi.store.refusals.isEmpty)

        // D2: Even while connecting, an unpaired PC stays in Found on network, never Paired.
        let conn = network.wifi.pooledConnection(for: box)
        conn.markConnecting()
        network.wifi.discoveredServers = [box]
        XCTAssertTrue(coordinator.pairedFacts.isEmpty, "unpaired PC must not jump to Paired while connecting")
        XCTAssertEqual(coordinator.foundFacts.map(\.id), [box.id])
        XCTAssertEqual(coordinator.foundFacts.first?.state, .connecting)
        XCTAssertEqual(coordinator.foundFacts.first?.record, .unpaired)
    }

    func testMoonlightRefusalPersistsAcrossRestartAndUnpairedManualHostPrunesWhenOffline() async throws {
        let defaults = try TestDefaults.fresh(self)
        let gateway = ScriptedMoonlightGateway()
        let host = MoonlightHost(name: "Sun", address: "10.0.0.55", uniqueId: "uid-1")
        let pairedXml = "<root status_code=\"200\"><hostname>Sun</hostname><uniqueid>uid-1</uniqueid><PairStatus>1</PairStatus></root>"
        let unpairedXml = "<root status_code=\"200\"><hostname>Sun</hostname><uniqueid>uid-1</uniqueid><PairStatus>0</PairStatus></root>"
        gateway.answerPlain("/serverinfo", .init(status: 200, body: pairedXml))
        gateway.answerSecure("/serverinfo", .init(status: 200, body: unpairedXml))

        let store1 = MoonlightHostStore(defaults: defaults)
        store1.put(RememberedMoonlightHost(host: host, paired: true))
        let manager1 = MoonlightConnectionManager(
            store: store1,
            gateway: gateway,
            identity: nil,
            edges: FakeMoonlightEdges(),
            discover: { [] }
        )
        let probe = await manager1.probe(host)
        XCTAssertEqual(probe.trust, .trustLost)
        XCTAssertEqual(store1.host(id: host.id)?.refused, true)
        XCTAssertEqual(store1.host(id: host.id)?.paired, false)

        // Fresh manager over same defaults reads persisted refusal as .stale / .refused.
        let manager2 = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: gateway,
            identity: nil,
            edges: FakeMoonlightEdges(),
            discover: { [] }
        )
        let wifi = WifiConnectionManager(
            store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil)),
            deviceName: { "Phone" },
            discovery: WifiConnectionManager.DiscoveryPaths { WifiConnectionManager.ScanResult(mdns: [], localNetworkDenied: false) },
            makeTicker: { ManualTicker() }
        )
        let hub = ConnectionHub(wifi: wifi, moonlight: manager2)
        XCTAssertEqual(hub.summary(host.id)?.live, .stale)
        XCTAssertEqual(hub.summary(host.id)?.record, .refused)

        // D4: Unpaired manual host drops from discoveredHosts when a fresh scan finds it offline.
        let manualHost = MoonlightHost(name: "Manual", address: "10.0.0.77", manual: true)
        manager2.store.put(RememberedMoonlightHost(host: manualHost, paired: false))
        manager2.publishRemembered()
        manager2.mergeDiscovered(manualHost)
        XCTAssertTrue(manager2.isDiscovered(manualHost.id))
        gateway.answerPlain("/serverinfo", .unreachable)
        manager2.startDiscovery()
        let pruned = await waitUntil { !manager2.isDiscovered(manualHost.id) }
        XCTAssertTrue(pruned, "D4: offline manual unpaired host must be pruned on fresh scan")
    }

    func testBackupRestoredKeylessSatelliteStandsInFoundOnColdStartWithoutDialingAndTransientKeychainErrorNeverDemotes() throws {
        let defaults = try TestDefaults.fresh(self)
        let identityStore = InMemoryInstallIdentityStore()
        let desk = DiscoveredServer(name: "Alpha Desk", ip: "192.0.2.30", udpPort: 9876, machineId: "desk-cold")
        let preStore = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil))
        preStore.remember(desk)

        // Cold start with confirmed-empty KeyStore (e.g. backup restore): unpaired before autoReconnectAll ever runs.
        let network = NetworkStack(
            defaults: defaults,
            keyStore: InMemoryKeyStore(),
            pins: CertPins(file: nil),
            identityStore: identityStore,
            options: .isolated,
            makeTicker: { ManualTicker() },
            deviceName: { "Phone" }
        )
        let coordinator = ConnectionsCoordinator(
            network: network,
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            screen: ScreenSessionManager.quiet()
        )
        XCTAssertEqual(network.hub.summary(desk.id)?.record, .unpaired)
        XCTAssertTrue(coordinator.pairedFacts.isEmpty, "backup-restored keyless PC must never start in Paired")
        XCTAssertEqual(coordinator.foundFacts.map(\.id), [desk.id])

        // Live discovered PCs sort ahead of offline backup-restored unpaired PCs regardless of alphabet.
        let liveServer = DiscoveredServer(name: "Zeta Live", ip: "192.0.2.31", udpPort: 9876, machineId: "zeta-live")
        network.wifi.discoveredServers = [liveServer]
        XCTAssertEqual(coordinator.foundFacts.map(\.id), [liveServer.id, desk.id])

        // autoReconnectAll must skip it without pooling or flashing Connecting.
        network.wifi.autoReconnectAll()
        XCTAssertNil(network.wifi.connections[desk.id], "keyless remembered PC must not be dialed on autoReconnectAll")

        // Transient Keychain listing failure (pairingKeyIds() == nil) on same device must never demote a remembered PC.
        let transient = NetworkStack(
            defaults: defaults,
            keyStore: UnreadableKeyStore(),
            pins: CertPins(file: nil),
            identityStore: identityStore,
            options: .isolated,
            makeTicker: { ManualTicker() },
            deviceName: { "Phone" }
        )
        XCTAssertEqual(transient.hub.summary(desk.id)?.record, .paired)
    }
}

private struct UnreadableKeyStore: KeyStore {
    func pairingKeyHex(for _: String) -> String? {
        nil
    }

    func setPairingKeyHex(_: String, for _: String) -> Bool {
        false
    }

    func removePairingKey(for _: String) -> Bool {
        false
    }

    func pairingKeyIds() -> [String]? {
        nil
    }
}
