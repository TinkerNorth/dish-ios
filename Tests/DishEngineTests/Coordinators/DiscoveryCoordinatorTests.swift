// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import Observation
import Synchronization
import XCTest
@testable import DishEngine

@MainActor
private final class MutableLocalNetworkAccess: LocalNetworkAccess {
    var status: LocalNetworkStatus
    private(set) var asks = 0
    private(set) var scans = 0

    init(status: LocalNetworkStatus) {
        self.status = status
    }

    func ask() {
        asks += 1
    }

    func scan() {
        scans += 1
    }
}

private final class CounterBox: Sendable {
    private let storage = Mutex(0)

    var count: Int {
        storage.withLock { $0 }
    }

    func increment() {
        storage.withLock { $0 += 1 }
    }
}

@MainActor
private final class DiscoveryCallbackRecorder {
    var wifiPush: (@MainActor @Sendable ([DiscoveredServer], Bool) -> Void)?
    var moonlightPush: (@MainActor @Sendable ([MoonlightHost]) -> Void)?
}

@MainActor
final class DiscoveryCoordinatorTests: XCTestCase {

    @MainActor
    private final class Harness {
        let model: AppContainer
        let access: MutableLocalNetworkAccess
        let gateway = ScriptedMoonlightGateway()
        let wifiStartCount = CounterBox()
        let moonlightStartCount = CounterBox()
        let wifiCancel = CounterBox()
        let moonlightCancel = CounterBox()
        let recorder = DiscoveryCallbackRecorder()

        var wifiStarts: Int {
            wifiStartCount.count
        }

        var moonlightStarts: Int {
            moonlightStartCount.count
        }

        var wifiPush: (@MainActor @Sendable ([DiscoveredServer], Bool) -> Void)? {
            recorder.wifiPush
        }

        var moonlightPush: (@MainActor @Sendable ([MoonlightHost]) -> Void)? {
            recorder.moonlightPush
        }

        init(_ test: XCTestCase, localNetworkStatus: LocalNetworkStatus = .unknown) throws {
            let defaults = try TestDefaults.fresh(test)
            access = MutableLocalNetworkAccess(status: localNetworkStatus)
            let wifi = Self.makeWifi(defaults: defaults, starts: wifiStartCount, cancels: wifiCancel, recorder: recorder)
            let moonlight = Self.makeMoonlight(
                defaults: defaults,
                gateway: gateway,
                starts: moonlightStartCount,
                cancels: moonlightCancel,
                recorder: recorder
            )
            model = AppContainer(
                onboarding: OnboardingPreferenceStore(defaults: defaults),
                appearance: AppearancePreferenceStore(defaults: defaults),
                device: DevicePreferenceStore(defaults: defaults),
                streaming: StreamingPreferenceStore(defaults: defaults),
                streamSettings: StreamSettingsStores(defaults: defaults),
                padArrange: PadArrangeStore(defaults: defaults),
                clock: ClockSource(ticker: ManualTicker(), now: Date.init),
                localNetwork: access,
                pads: ControllerStack(source: FakeControllerSource(), defaults: defaults),
                network: NetworkStack(wifi: wifi, moonlight: moonlight),
                tips: RecordedTipStore(shelf: .success([])),
                motionSensor: FakeMotionSensor(),
                resendTicker: ManualTicker(),
                controllerDb: .offline(defaults: defaults)
            )
        }

        private static func makeWifi(
            defaults: UserDefaults,
            starts: CounterBox,
            cancels: CounterBox,
            recorder: DiscoveryCallbackRecorder
        ) -> WifiConnectionManager {
            WifiConnectionManager(
                store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(file: nil)),
                deviceName: testDeviceName,
                approvalPolling: .fast,
                discovery: WifiConnectionManager.DiscoveryPaths(
                    scan: { WifiConnectionManager.ScanResult(mdns: [], localNetworkDenied: false) },
                    startContinuous: { onUpdate in
                        starts.increment()
                        Task { @MainActor in recorder.wifiPush = onUpdate }
                        return WifiConnectionManager.ContinuousDiscoveryHandle {
                            cancels.increment()
                        }
                    }
                )
            )
        }

        private static func makeMoonlight(
            defaults: UserDefaults,
            gateway: ScriptedMoonlightGateway,
            starts: CounterBox,
            cancels: CounterBox,
            recorder: DiscoveryCallbackRecorder
        ) -> MoonlightConnectionManager {
            MoonlightConnectionManager(
                store: MoonlightHostStore(defaults: defaults),
                gateway: gateway,
                identity: nil,
                edges: FakeMoonlightEdges(),
                discover: { [] },
                continuousDiscover: { onUpdate in
                    starts.increment()
                    Task { @MainActor in recorder.moonlightPush = onUpdate }
                    return WifiConnectionManager.ContinuousDiscoveryHandle {
                        cancels.increment()
                    }
                }
            )
        }
    }

    func testUnprimedForegroundDoesNotStartContinuousDiscoveryUntilPrimed() throws {
        let harness = try Harness(self)
        harness.model.connectionsStore.pageAppeared(.home)
        harness.model.enteredForeground()

        XCTAssertEqual(harness.wifiStarts, 0, "D-67: cold unprimed launch must not start Bonjour browsing")
        XCTAssertEqual(harness.moonlightStarts, 0)
        XCTAssertFalse(harness.model.connectionsStore.connectionsFacts.localNetworkPrimed)
        XCTAssertFalse(harness.model.connectionsStore.connectionsFacts.scanning)

        harness.model.connectionsStore.primeLocalNetwork()
        XCTAssertTrue(harness.model.connectionsStore.connectionsFacts.localNetworkPrimed)
        XCTAssertEqual(harness.access.asks, 1)
        XCTAssertEqual(harness.wifiStarts, 1)
        XCTAssertEqual(harness.moonlightStarts, 1)
        XCTAssertTrue(harness.model.connectionsStore.connectionsFacts.scanning)
    }

    func testForegroundBackgroundInactiveAndDeniedLifecycleTogglesBothBrowsers() throws {
        let harness = try Harness(self, localNetworkStatus: .allowed)
        harness.model.onboarding.markLocalNetworkPrimed()
        harness.model.connectionsStore.pageAppeared(.home)
        harness.model.enteredForeground()

        XCTAssertEqual(harness.wifiStarts, 1)
        XCTAssertEqual(harness.moonlightStarts, 1)
        XCTAssertTrue(harness.model.connectionsStore.connectionsFacts.scanning)

        harness.model.enteredInactive()
        XCTAssertEqual(harness.wifiCancel.count, 1)
        XCTAssertEqual(harness.moonlightCancel.count, 1)
        XCTAssertFalse(harness.model.connectionsStore.connectionsFacts.scanning)

        harness.model.enteredForeground()
        XCTAssertEqual(harness.wifiStarts, 2)
        XCTAssertEqual(harness.moonlightStarts, 2)
        XCTAssertTrue(harness.model.connectionsStore.connectionsFacts.scanning)

        harness.model.enteredBackground()
        XCTAssertEqual(harness.wifiCancel.count, 2)
        XCTAssertEqual(harness.moonlightCancel.count, 2)
        XCTAssertFalse(harness.model.connectionsStore.connectionsFacts.scanning)

        harness.model.enteredForeground()
        XCTAssertEqual(harness.wifiStarts, 3)
        XCTAssertEqual(harness.moonlightStarts, 3)

        harness.access.status = .denied
        harness.model.syncContinuousDiscovery()
        XCTAssertEqual(harness.wifiCancel.count, 3, "denied OS policy pauses continuous browsing immediately")
        XCTAssertEqual(harness.moonlightCancel.count, 3)

        harness.model.enteredForeground()
        XCTAssertEqual(harness.access.scans, 1, "returning to foreground re-probes Settings permission when denied")
    }

    func testContinuousDiscoveryPausesDuringActiveStreamOutsideConnectionsAndSetup() throws {
        let harness = try Harness(self, localNetworkStatus: .allowed)
        harness.model.onboarding.markLocalNetworkPrimed()
        harness.model.connectionsStore.pageAppeared(.home)
        harness.model.enteredForeground()
        XCTAssertEqual(harness.wifiStarts, 1)
        XCTAssertEqual(harness.moonlightStarts, 1)

        // Start a live session in the pool outside Connections/Setup.
        let host = MoonlightHost(name: "Office PC", address: "192.0.2.5")
        let conn = harness.model.network.moonlight.findOrCreate(host)
        _ = conn.apply(.startRequested)
        _ = conn.apply(.serverInfoOk(paired: true, remembered: true, identityChanged: false))
        _ = conn.apply(.launchOk)
        _ = conn.apply(.rtspReady)
        for _ in MoonlightRtspStep.allCases {
            _ = conn.apply(.rtspStepOk)
        }
        _ = conn.apply(.controlConnected)
        XCTAssertEqual(conn.phase, .streaming)
        harness.model.syncContinuousDiscovery()

        XCTAssertEqual(harness.wifiCancel.count, 1, "active streaming outside Connections/Setup pauses Wi-Fi browse")
        XCTAssertEqual(harness.moonlightCancel.count, 1)

        // Navigating to Connections resumes discovery even while streaming.
        harness.model.connectionsStore.pageAppeared(.connections)
        XCTAssertEqual(harness.wifiStarts, 2)
        XCTAssertEqual(harness.moonlightStarts, 2)

        // Leaving Connections pauses it again while the stream continues.
        harness.model.connectionsStore.pageDisappeared(.connections)
        XCTAssertEqual(harness.wifiCancel.count, 2)
        XCTAssertEqual(harness.moonlightCancel.count, 2)

        // Opening Pick your PC step in Setup resumes discovery even while streaming.
        harness.model.connectionsStore.pageAppeared(.setupPickPC)
        XCTAssertEqual(harness.wifiStarts, 3)
        XCTAssertEqual(harness.moonlightStarts, 3)
        harness.model.connectionsStore.pageDisappeared(.setupPickPC)
        XCTAssertEqual(harness.wifiCancel.count, 3)
        XCTAssertEqual(harness.moonlightCancel.count, 3)

        // Stopping the stream resumes foreground continuous discovery on Home automatically.
        _ = conn.apply(.stopRequested)
        XCTAssertEqual(conn.phase, .idle)
        harness.model.syncContinuousDiscovery()
        XCTAssertEqual(harness.wifiStarts, 4)
        XCTAssertEqual(harness.moonlightStarts, 4)
    }

    func testUnchangedContinuousDiscoverySweepsEmitZeroObservationInvalidations() async throws {
        let harness = try Harness(self, localNetworkStatus: .allowed)
        harness.model.onboarding.markLocalNetworkPrimed()
        harness.model.connectionsStore.pageAppeared(.home)
        harness.model.enteredForeground()
        let started = await waitUntil { harness.wifiPush != nil && harness.moonlightPush != nil }
        XCTAssertTrue(started)

        let server = DiscoveredServer(name: "Den PC", ip: "192.168.1.20", machineId: "den")
        let host = MoonlightHost(name: "Stream Rig", address: "192.168.1.30")
        harness.wifiPush?([server], false)
        harness.moonlightPush?([host])

        let invalidations = CounterBox()
        withObservationTracking {
            _ = harness.model.network.wifi.discoveredServers
            _ = harness.model.network.moonlight.discoveredHosts
        } onChange: {
            invalidations.increment()
        }

        // Identical sweeps emit ZERO invalidations.
        harness.wifiPush?([server], false)
        harness.moonlightPush?([host])
        XCTAssertEqual(invalidations.count, 0, "idle unchanged discovery sweeps must produce zero SwiftUI invalidations")

        // A genuinely changed host emits once.
        let renamed = DiscoveredServer(name: "Den PC Renamed", ip: "192.168.1.20", machineId: "den")
        harness.wifiPush?([renamed], false)
        XCTAssertEqual(invalidations.count, 1)
    }

    func testHomeSurfacesDiscoveredUnpairedSatelliteAndMoonlightHostsWithOneTapPair() async throws {
        let harness = try Harness(self, localNetworkStatus: .allowed)
        harness.model.onboarding.markLocalNetworkPrimed()
        harness.model.connectionsStore.pageAppeared(.home)
        harness.model.enteredForeground()
        let started = await waitUntil { harness.wifiPush != nil && harness.moonlightPush != nil }
        XCTAssertTrue(started)

        let satellite = DiscoveredServer(name: "Living Room PC", ip: "192.168.1.10", machineId: "lr")
        let moonlight = MoonlightHost(name: "Couch Rig", address: "192.168.1.40")
        harness.wifiPush?([satellite], false)
        harness.moonlightPush?([moonlight])

        let found = harness.model.connectionsStore.connectionsFacts.found
        XCTAssertEqual(found.map(\.name), ["Couch Rig", "Living Room PC"])
        XCTAssertEqual(found.map(\.kind), [.moonlight, .satellite])
        XCTAssertEqual(found.map(\.state), [.needsPairing, .needsPairing])

        // 1-tap Pair on Moonlight host routes cleanly through PairingCoordinator.
        harness.model.connectionsStore.beginPairing(serverId: moonlight.id)
        XCTAssertEqual(harness.model.connectionsStore.activePairingSheetId, moonlight.id)
        XCTAssertEqual(harness.model.connectionsStore.openMoonlightPairing?.host.id, moonlight.id)
        harness.model.connectionsStore.cancelPairing(moonlight.id)
        XCTAssertNil(harness.model.connectionsStore.activePairingSheetId)
    }

    func testConnectCustomMoonlightValidatesAndProbesOrReportsFailure() async throws {
        let harness = try Harness(self, localNetworkStatus: .allowed)
        XCTAssertFalse(harness.model.connectionsStore.connectCustomMoonlight("fd00::1"), "bare IPv6 rejected cleanly")
        XCTAssertFalse(harness.model.connectionsStore.connectCustomMoonlight("   "))

        harness.gateway.answerPlain(
            "/serverinfo",
            ScriptedMoonlightGateway.reply("<root status_code=\"200\"><hostname>Workshop</hostname><uniqueid>ws-1</uniqueid></root>")
        )
        XCTAssertTrue(harness.model.connectionsStore.connectCustomMoonlight("192.168.1.88:47989"))

        let foundCustom = await waitUntil { !harness.model.addingCustomMoonlight }
        XCTAssertTrue(foundCustom)
        XCTAssertEqual(harness.model.network.moonlight.discoveredHosts.map(\.address), ["192.168.1.88"])
        XCTAssertEqual(harness.model.connectionsStore.activePairingSheetId, "moonlight:192.168.1.88")
        harness.model.connectionsStore.cancelPairing("moonlight:192.168.1.88")

        // Unreachable custom Moonlight host sets error fact cleanly.
        harness.gateway.answerPlain("/serverinfo", .unreachable)
        XCTAssertTrue(harness.model.connectionsStore.connectCustomMoonlight("192.0.2.99"))
        let failedCustom = await waitUntil { !harness.model.addingCustomMoonlight }
        XCTAssertTrue(failedCustom)
        XCTAssertEqual(
            harness.model.connectionsStore.connectionsFacts.addedMoonlightByAddress,
            AddedMoonlightByAddressFact(address: "192.0.2.99", connecting: false, notAnswered: true)
        )
    }

    func testDirectDiscoveryCoordinatorStateSourcesAndScanControls() async throws {
        let harness = try Harness(self, localNetworkStatus: .allowed)
        let discovery = harness.model.coordinators.discovery

        XCTAssertFalse(discovery.isSceneActiveSource.state)
        XCTAssertFalse(discovery.isPlayCoverActiveSource.state)
        XCTAssertFalse(discovery.isDimCoverActiveSource.state)
        XCTAssertEqual(discovery.visiblePagesSource.state, [])
        XCTAssertFalse(discovery.canScanLocalNetwork)
        XCTAssertFalse(discovery.hasActiveStreamingSession)

        discovery.isSceneActive = true
        discovery.markPageAppeared(.connections)
        XCTAssertEqual(discovery.visiblePages, [.connections])
        discovery.setDimCoverActive(true)
        XCTAssertTrue(discovery.isDimCoverActive)
        discovery.setDimCoverActive(false)
        discovery.setPlayCoverActive(true)
        XCTAssertTrue(discovery.isPlayCoverActive)
        discovery.setPlayCoverActive(false)

        discovery.observeDiscoveryGate()
        discovery.startScan()
        XCTAssertTrue(discovery.canScanLocalNetwork)
        discovery.scanIfPrimed()
        await discovery.refreshConnections()
        discovery.markPageDisappeared(.connections)
        XCTAssertEqual(discovery.visiblePages, [])
    }
}
