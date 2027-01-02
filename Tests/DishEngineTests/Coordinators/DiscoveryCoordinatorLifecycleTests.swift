// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import Synchronization
import XCTest
@testable import DishEngine

private final class ScriptedWatch: LocalNetworkWatching {
    private let state = Mutex<(running: Bool, starts: Int, stops: Int)>((false, 0, 0))

    var isRunning: Bool {
        state.withLock { $0.running }
    }

    var starts: Int {
        state.withLock { $0.starts }
    }

    var stops: Int {
        state.withLock { $0.stops }
    }

    func start(granted: @escaping @Sendable () -> Void) {
        _ = granted
        state.withLock {
            guard !$0.running else { return }
            $0.running = true
            $0.starts += 1
        }
    }

    func stop() {
        state.withLock {
            guard $0.running else { return }
            $0.running = false
            $0.stops += 1
        }
    }
}

private final class LifecycleCounter: Sendable {
    private let storage = Mutex(0)

    var count: Int {
        storage.withLock { $0 }
    }

    func increment() {
        storage.withLock { $0 += 1 }
    }
}

@MainActor
private final class ScriptedAccess: LocalNetworkAccess {
    var status: LocalNetworkStatus
    private(set) var scans = 0
    private(set) var watchResumes = 0

    init(status: LocalNetworkStatus) {
        self.status = status
    }

    func ask() {}
    func scan() {
        scans += 1
    }

    func resumeWatchIfDenied() {
        watchResumes += 1
    }
}

@MainActor
final class DiscoveryCoordinatorLifecycleTests: XCTestCase {

    private func makeModel(
        defaults: UserDefaults,
        keyStore: InMemoryKeyStore = InMemoryKeyStore(),
        access: any LocalNetworkAccess,
        wifiOverride: WifiConnectionManager? = nil,
        gateway: ScriptedMoonlightGateway = ScriptedMoonlightGateway(),
        wifiStarts: LifecycleCounter = LifecycleCounter(),
        wifiCancels: LifecycleCounter = LifecycleCounter(),
        moonlightStarts: LifecycleCounter = LifecycleCounter(),
        moonlightCancels: LifecycleCounter = LifecycleCounter()
    ) -> AppContainer {
        let wifi = wifiOverride ?? WifiConnectionManager(
            store: ConnectionStore(defaults: defaults, keyStore: keyStore, pins: CertPins(file: nil)),
            deviceName: testDeviceName,
            approvalPolling: .fast,
            discovery: WifiConnectionManager.DiscoveryPaths(
                scan: { WifiConnectionManager.ScanResult(mdns: [], localNetworkDenied: false) },
                startContinuous: { _ in
                    wifiStarts.increment()
                    return WifiConnectionManager.ContinuousDiscoveryHandle { wifiCancels.increment() }
                }
            )
        )
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: gateway,
            identity: nil,
            edges: FakeMoonlightEdges(),
            discover: { [] },
            continuousDiscover: { _ in
                moonlightStarts.increment()
                return WifiConnectionManager.ContinuousDiscoveryHandle { moonlightCancels.increment() }
            }
        )
        return AppContainer(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            streamSettings: StreamSettingsStores(defaults: defaults),
            padArrange: PadArrangeStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: access,
            pads: ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad]), defaults: defaults),
            network: NetworkStack(wifi: wifi, moonlight: moonlight),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults)
        )
    }

    private func seedRememberedSatellite(
        into model: AppContainer,
        satellite: FakeSatellite,
        ports: FakeSatellite.Ports,
        keyStore: InMemoryKeyStore
    ) -> String {
        let server = DiscoveredServer(
            name: "Den PC",
            ip: "127.0.0.1",
            udpPort: Int(ports.udp),
            pairPort: Int(ports.rest),
            httpPort: Int(ports.rest),
            machineId: satellite.machineId
        )
        let keyHex = String(repeating: "2e", count: 32)
        satellite.pairingKeyHex = keyHex
        keyStore.setPairingKeyHex(keyHex, for: server.id)
        model.network.wifi.store.remember(server)
        model.network.wifi.refreshRemembered()
        return server.id
    }

    func testIdleConnectedSatelliteDoesNotPauseDiscoveryAndBoundStreamingDoes() async throws {
        let defaults = try TestDefaults.fresh(self)
        let satellite = try FakeSatellite()
        let ports = try satellite.start()
        try satellite.requireHTTPSTransport()
        defer { satellite.stop() }

        let keyStore = InMemoryKeyStore()
        let starts = LifecycleCounter()
        let cancels = LifecycleCounter()
        let model = makeModel(
            defaults: defaults,
            keyStore: keyStore,
            access: ScriptedAccess(status: .allowed),
            wifiStarts: starts,
            wifiCancels: cancels
        )
        let serverId = seedRememberedSatellite(into: model, satellite: satellite, ports: ports, keyStore: keyStore)

        model.onboarding.markLocalNetworkPrimed()
        model.connectionsStore.pageAppeared(.home)
        model.enteredForeground()
        XCTAssertEqual(starts.count, 1)

        let becameLive = await waitUntil { model.network.wifi.get(serverId)?.state == .live }
        XCTAssertTrue(becameLive)
        XCTAssertEqual(model.network.wifi.get(serverId)?.state, .live)
        XCTAssertEqual(cancels.count, 0, "idle connected Satellite with 0 bound controllers must NOT pause discovery")
        XCTAssertTrue(model.network.wifi.isContinuousDiscoveryActive)

        model.controllersStore.bind(slotId: SatelliteModelFixture.pad.id, to: serverId)
        XCTAssertEqual(cancels.count, 1, "bound streaming Satellite pauses discovery outside Connections/Setup")
        XCTAssertFalse(model.network.wifi.isContinuousDiscoveryActive)

        model.controllersStore.unbind(slotId: SatelliteModelFixture.pad.id)
        XCTAssertEqual(starts.count, 2, "0 bound controllers resumes discovery")
        XCTAssertTrue(model.network.wifi.isContinuousDiscoveryActive)
        model.network.wifi.disconnect(id: serverId)
    }

    func testPlayCoverAndDimCoverPauseDiscoveryEvenWhileConnectionsMountedUnderneath() throws {
        let defaults = try TestDefaults.fresh(self)
        let wifiStarts = LifecycleCounter()
        let wifiCancels = LifecycleCounter()
        let mlStarts = LifecycleCounter()
        let mlCancels = LifecycleCounter()
        let model = makeModel(
            defaults: defaults,
            access: ScriptedAccess(status: .allowed),
            wifiStarts: wifiStarts,
            wifiCancels: wifiCancels,
            moonlightStarts: mlStarts,
            moonlightCancels: mlCancels
        )
        model.onboarding.markLocalNetworkPrimed()
        model.connectionsStore.pageAppeared(.connections)
        model.enteredForeground()
        XCTAssertEqual(wifiStarts.count, 1)
        XCTAssertEqual(mlStarts.count, 1)

        model.connectionsStore.pageAppeared(.dim)
        XCTAssertEqual(wifiCancels.count, 1)
        XCTAssertEqual(mlCancels.count, 1)
        XCTAssertFalse(model.connectionsStore.connectionsFacts.scanning)

        model.connectionsStore.pageDisappeared(.dim)
        XCTAssertEqual(wifiStarts.count, 2)
        XCTAssertEqual(mlStarts.count, 2)

        model.connectionsStore.setPlayCoverActive(true)
        XCTAssertEqual(wifiCancels.count, 2)
        XCTAssertEqual(mlCancels.count, 2)

        model.connectionsStore.setPlayCoverActive(false)
        XCTAssertEqual(wifiStarts.count, 3)
        XCTAssertEqual(mlStarts.count, 3)

        model.playStore.openPlay(.mouse)
        XCTAssertEqual(wifiCancels.count, 3)
        XCTAssertEqual(mlCancels.count, 3)
        model.playStore.closePlay()
        XCTAssertEqual(wifiStarts.count, 4)
        XCTAssertEqual(mlStarts.count, 4)
    }

    func testLaunchAutoReconnectAllIsGuardedOnLocalNetworkPrimed() throws {
        let defaults = try TestDefaults.fresh(self)
        let keyStore = InMemoryKeyStore()
        let remembered = TestNetwork.satellite("den")
        let preStore = ConnectionStore(defaults: defaults, keyStore: keyStore, pins: CertPins(file: nil))
        preStore.remember(remembered)
        keyStore.setPairingKeyHex(String(repeating: "2e", count: 32), for: remembered.id)

        let unprimedModel = makeModel(defaults: defaults, keyStore: keyStore, access: ScriptedAccess(status: .unknown))
        XCTAssertNil(unprimedModel.network.wifi.get(remembered.id), "unprimed launch must not touch LAN via autoReconnectAll")

        unprimedModel.connectionsStore.primeLocalNetwork()
        XCTAssertNotNil(unprimedModel.network.wifi.get(remembered.id), "primeLocalNetwork triggers autoReconnectAll")
        unprimedModel.network.wifi.disconnect(id: remembered.id)

        let primedModel = makeModel(defaults: defaults, keyStore: keyStore, access: ScriptedAccess(status: .allowed))
        XCTAssertNotNil(primedModel.network.wifi.get(remembered.id), "primed launch calls autoReconnectAll in wireNetwork")
        primedModel.network.wifi.disconnect(id: remembered.id)
    }

    func testLocalNetworkWatchStopsOnInactiveAndBackgroundAndRearmsOnForeground() async throws {
        let defaults = try TestDefaults.fresh(self)
        let wifi = WifiConnectionManager(
            store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil)),
            deviceName: testDeviceName,
            discovery: .scripted([], denied: true)
        )
        let watch = ScriptedWatch()
        let access = BonjourLocalNetworkAccess(wifi: wifi, watch: watch)
        let model = makeModel(defaults: defaults, access: access, wifiOverride: wifi)

        model.connectionsStore.primeLocalNetwork()
        for _ in 0 ..< 40 {
            if access.status == .denied {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(access.status, .denied)
        XCTAssertTrue(access.isWatchRunning)
        XCTAssertEqual(watch.starts, 1)

        model.enteredInactive()
        XCTAssertFalse(access.isWatchRunning, "LocalNetworkWatch must stop immediately on inactive")
        XCTAssertEqual(watch.stops, 1)

        model.enteredForeground()
        XCTAssertTrue(access.isWatchRunning, "LocalNetworkWatch re-arms cleanly on foreground when denied")
        XCTAssertEqual(watch.starts, 2)

        model.enteredBackground()
        XCTAssertFalse(access.isWatchRunning, "LocalNetworkWatch must stop immediately on background")
        XCTAssertEqual(watch.stops, 2)
    }

    func testEnteredForegroundIsGuardedOnLocalNetworkPrimed() throws {
        let defaults = try TestDefaults.fresh(self)
        let keyStore = InMemoryKeyStore()
        let remembered = TestNetwork.satellite("den")
        let preStore = ConnectionStore(defaults: defaults, keyStore: keyStore, pins: CertPins(file: nil))
        preStore.remember(remembered)
        keyStore.setPairingKeyHex(String(repeating: "2e", count: 32), for: remembered.id)

        let access = ScriptedAccess(status: .denied)
        let model = makeModel(defaults: defaults, keyStore: keyStore, access: access)

        model.enteredForeground()
        XCTAssertNil(model.network.wifi.get(remembered.id), "unprimed foreground must not touch LAN")
        XCTAssertEqual(access.scans, 0, "unprimed foreground must not scan even when denied")
        XCTAssertEqual(access.watchResumes, 0, "unprimed foreground must not arm Bonjour watch")

        model.onboarding.markLocalNetworkPrimed()
        model.enteredForeground()
        XCTAssertNotNil(model.network.wifi.get(remembered.id), "primed foreground resumes remembered hosts")
        XCTAssertEqual(access.watchResumes, 1, "primed foreground resumes watch")
        XCTAssertEqual(access.scans, 1, "primed foreground re-scans when denied")
        model.network.wifi.disconnect(id: remembered.id)
    }

    func testEnteredForegroundAfterPrimerRestoresWatchPermissionWhenStatusIsUnknown() throws {
        let defaults = try TestDefaults.fresh(self)
        let wifi = WifiConnectionManager(
            store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil)),
            deviceName: testDeviceName,
            discovery: .scripted([])
        )
        let watch = ScriptedWatch()
        let access = BonjourLocalNetworkAccess(wifi: wifi, watch: watch)
        let model = makeModel(defaults: defaults, access: access, wifiOverride: wifi)

        model.onboarding.markLocalNetworkPrimed()
        XCTAssertEqual(access.status, .unknown)
        model.enteredInactive()
        model.enteredForeground()
        wifi.onLocalNetworkDenied?()
        XCTAssertTrue(access.isWatchRunning, "foreground after inactive must re-enable watchAllowed even when status was unknown")
    }

    func testMoonlightScanningIsIncludedInIsScanningOrDiscovering() throws {
        let defaults = try TestDefaults.fresh(self)
        let model = makeModel(defaults: defaults, access: ScriptedAccess(status: .allowed))
        XCTAssertFalse(model.isScanningOrDiscovering)
        model.network.moonlight.startContinuousDiscovery()
        XCTAssertTrue(model.isScanningOrDiscovering)
        XCTAssertTrue(model.connectionsStore.connectionsFacts.scanning)
        model.network.moonlight.stopContinuousDiscovery()
        XCTAssertFalse(model.isScanningOrDiscovering)
    }

    func testAlreadyPairedMoonlightCustomConnectionCompletesWithoutPairSheet() async throws {
        let defaults = try TestDefaults.fresh(self)
        let gateway = ScriptedMoonlightGateway()
        let model = makeModel(defaults: defaults, access: ScriptedAccess(status: .allowed), gateway: gateway)
        let pairedHost = MoonlightHost(name: "Workshop", address: "192.168.1.88", uniqueId: "ws-1", manual: true)
        model.network.moonlight.rememberPaired(pairedHost, paired: true, answeredUniqueId: "ws-1")
        gateway.answerPlain(
            "/serverinfo",
            ScriptedMoonlightGateway.reply("<root status_code=\"200\"><hostname>Workshop</hostname><uniqueid>ws-1</uniqueid></root>")
        )

        model.connectionsStore.pageAppeared(.addByAddress)
        XCTAssertTrue(model.connectionsStore.connectCustomMoonlight("192.168.1.88:47989"))
        for _ in 0 ..< 40 {
            if !model.addingCustomMoonlight {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(model.connectionsStore.activePairingSheetId, "already-paired Moonlight must not open PairSheet")
        XCTAssertEqual(model.connectionsStore.connectionsFacts.addedMoonlightByAddress?.completed, true)
        model.connectionsStore.pageDisappeared(.addByAddress)
        XCTAssertEqual(model.connectionsStore.connectionsFacts.addedMoonlightByAddress?.completed, false)
    }

    func testAlreadyPairedSatelliteCustomConnectionCompletesWithoutPairSheet() async throws {
        let fixture = try SatelliteModelFixture(self)
        defer { fixture.tearDown() }
        fixture.prePair()

        fixture.container.connectionsStore.pageAppeared(.addByAddress)
        XCTAssertTrue(fixture.container.connectionsStore.addByAddress("127.0.0.1:\(fixture.ports.rest)", udpPort: "\(fixture.ports.udp)"))
        let live = await fixture.waitUntil { fixture.container.connectionsStore.connectionsFacts.addedByAddress?.completed == true }
        XCTAssertTrue(live, "already-paired Satellite sets completed = true for AddByAddressSheet dismissal")
        XCTAssertNil(fixture.container.connectionsStore.activePairingSheetId)

        fixture.container.connectionsStore.pageAppeared(.addByAddress)
        XCTAssertTrue(fixture.container.connectionsStore.addByAddress("127.0.0.1:\(fixture.ports.rest)", udpPort: "\(fixture.ports.udp)"))
        XCTAssertEqual(fixture.container.connectionsStore.connectionsFacts.addedByAddress?.completed, true)
    }
}
