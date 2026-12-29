// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation
import Synchronization
import XCTest
@testable import DishEngine

private final class FakeWakePacketSender: WakePacketSending {
    struct Request: Equatable, Sendable {
        let mac: String
        let ip: String?
    }

    private let state = Mutex<(requests: [Request], answer: Bool)>(([], true))

    var requests: [Request] {
        state.withLock(\.requests)
    }

    func wakeAndWait(
        macAddress: String,
        lastKnownIp: String?,
        isAwake: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        _ = await isAwake()
        return state.withLock { storage in
            storage.requests.append(Request(mac: macAddress, ip: lastKnownIp))
            return storage.answer
        }
    }
}

/// Deterministic sub-millisecond unit tests for Layer-3 domain coordinators
/// (`StreamSettingsCoordinator`, `WakeOnLanCoordinator`, `BindingApplyCoordinator`,
/// `PlaySurfaceCoordinator`) exercising injectable `Ticker` and `WakePacketSending` seams.
@MainActor
final class CoordinatorsUnitTests: XCTestCase {

    private func makeContainer(
        defaults: UserDefaults,
        applyBudgetTicker: ManualTicker = ManualTicker(),
        playGraceTicker: ManualTicker = ManualTicker(),
        streamDebounceTicker: ManualTicker = ManualTicker(),
        wakeSender: any WakePacketSending = FakeWakePacketSender()
    ) -> AppContainer {
        AppContainer(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: RecordedLocalNetworkAccess(),
            pads: ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad]), defaults: defaults),
            network: TestNetwork.stack(defaults: defaults),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults),
            seams: AppContainerSeams(
                lowPowerTicker: ManualTicker(),
                dimDriftTicker: ManualTicker(),
                applyBudgetTicker: applyBudgetTicker,
                playGraceTicker: playGraceTicker,
                streamDebounceTicker: streamDebounceTicker,
                wakeSender: wakeSender
            )
        )
    }

    func testStreamSettingsDebounceCoalescesViaManualTickerAndCancelsCleanly() throws {
        let defaults = try TestDefaults.fresh(self)
        let debounceTicker = ManualTicker()
        let container = makeContainer(defaults: defaults, streamDebounceTicker: debounceTicker)
        let pcId = "pc-debounce"
        container.network.moonlight.activeVideoHostId = pcId
        container.network.moonlight.activeVideoAppId = "game-1"

        // Schedule rapid debounced updates: last write wins, nothing applied until ticker fires.
        container.playStore.performQuickSettings(.updateDebounced { $0.bitrate = .mbps50 })
        container.playStore.performQuickSettings(.updateDebounced { $0.bitrate = .mbps35 })
        XCTAssertTrue(debounceTicker.running)
        XCTAssertEqual(debounceTicker.starts.last, StreamSettingsCoordinator.liveDebounceSeconds)
        XCTAssertFalse(container.hasActiveLiveSessionOverrides(for: pcId))

        // Cancel stops timer and discards pending mutation.
        container.playStore.performQuickSettings(.cancelDebounced)
        XCTAssertFalse(debounceTicker.running)
        XCTAssertFalse(container.hasActiveLiveSessionOverrides(for: pcId))

        // Re-schedule and fire ManualTicker synchronously (0 ms wall time!).
        container.playStore.performQuickSettings(.updateDebounced { $0.bitrate = .mbps80 })
        debounceTicker.fire()
        XCTAssertFalse(debounceTicker.running)
        XCTAssertEqual(container.settingsStore.resolvedStreamSettings(for: pcId, appId: "game-1").bitrate, .mbps80)

        // Flush applies immediately without waiting for ticker.
        container.playStore.performQuickSettings(.updateDebounced { $0.bitrate = .mbps20 })
        container.playStore.performQuickSettings(.flushDebounced)
        XCTAssertFalse(debounceTicker.running)
        XCTAssertEqual(container.settingsStore.resolvedStreamSettings(for: pcId, appId: "game-1").bitrate, .mbps20)
    }

    func testStreamSettingsCoordinatorIsolatesVideoAndAudioLiveDomains() throws {
        let defaults = try TestDefaults.fresh(self)
        let container = makeContainer(defaults: defaults)
        let pcId = "pc-d110"
        let appId = "elden"
        container.network.moonlight.activeVideoHostId = pcId
        container.network.moonlight.activeVideoAppId = appId

        container.playStore.performQuickSettings(.update {
            $0.frameRate = .fps120
            $0.audio = .surround51
        })
        XCTAssertTrue(container.coordinators.streamSettings.hasActiveLiveVideoOverrides(for: pcId))
        XCTAssertTrue(container.coordinators.streamSettings.hasActiveLiveAudioOverrides(for: pcId))

        // Saving video for PC promotes only video, leaving live audio override intact.
        container.playStore.performQuickSettings(.saveVideoForCurrentPc)
        XCTAssertEqual(container.settingsStore.perPcSparseSettings(for: pcId).frameRate, .fps120)
        XCTAssertNil(container.settingsStore.perPcSparseSettings(for: pcId).audio)
        XCTAssertFalse(container.coordinators.streamSettings.hasActiveLiveVideoOverrides(for: pcId))
        XCTAssertTrue(container.coordinators.streamSettings.hasActiveLiveAudioOverrides(for: pcId))

        // Saving audio for Game promotes only audio and clears remaining live overrides.
        container.playStore.performQuickSettings(.saveAudioForCurrentGame)
        XCTAssertEqual(container.settingsStore.perGameSparseSettings(for: pcId, appId: appId).audio, .surround51)
        XCTAssertFalse(container.hasActiveLiveSessionOverrides(for: pcId))
    }

    func testWakeOnLanCoordinatorUsesInjectedSenderAndResolvesDualProtocolPeer() async throws {
        let defaults = try TestDefaults.fresh(self)
        let fakeWake = FakeWakePacketSender()
        let container = makeContainer(defaults: defaults, wakeSender: fakeWake)

        let sat = DiscoveredServer(
            name: "Desk PC",
            ip: "192.168.1.50",
            udpPort: 9876,
            pairPort: 9877,
            httpPort: 9877,
            machineId: "desk-1",
            macAddress: "AA:BB:CC:DD:EE:FF"
        )
        container.network.wifi.store.remember(sat)
        container.network.wifi.refreshRemembered()

        var mlHost = MoonlightHost(name: "Desk PC", address: "192.168.1.50", uniqueId: "ml-desk-1")
        mlHost.macAddress = "AA:BB:CC:DD:EE:FF"
        container.network.moonlight.rememberPaired(mlHost, paired: true, answeredUniqueId: "ml-desk-1")

        XCTAssertTrue(container.connectionsStore.pcHasLearnedMac(for: sat.id))
        XCTAssertTrue(container.connectionsStore.hasDualProtocolPeer(for: sat.id))
        XCTAssertTrue(container.connectionsStore.hasDualProtocolPeer(for: mlHost.id))

        container.connectionsStore.wakePc(sat.id)
        for _ in 0 ..< 40 where fakeWake.requests.isEmpty || container.connectionsStore.isWakingPc(sat.id) {
            await Task.yield()
        }
        XCTAssertEqual(fakeWake.requests, [.init(mac: "AA:BB:CC:DD:EE:FF", ip: "192.168.1.50")])
        XCTAssertFalse(container.connectionsStore.isWakingPc(sat.id))
    }

    func testBindingApplyCoordinatorUsesInjected15SecondBudgetTicker() throws {
        let defaults = try TestDefaults.fresh(self)
        let budgetTicker = ManualTicker()
        let container = makeContainer(defaults: defaults, applyBudgetTicker: budgetTicker)

        let sat = TestNetwork.satellite("budget-pc")
        container.network.wifi.store.remember(sat)
        container.network.wifi.refreshRemembered()

        container.controllersStore.bind(slotId: SatelliteModelFixture.pad.id, to: sat.id)
        XCTAssertTrue(budgetTicker.running)
        XCTAssertEqual(budgetTicker.starts.last, applyBudgetSeconds)
        XCTAssertEqual(container.bindingProgress, .running(.binding))

        budgetTicker.fire()
        XCTAssertFalse(budgetTicker.running)
        XCTAssertEqual(container.bindingProgress, .failed(.hostUnreachable))
    }

    func testPlaySurfaceCoordinatorUsesInjected5SecondGraceTicker() throws {
        let defaults = try TestDefaults.fresh(self)
        let graceTicker = ManualTicker()
        let container = makeContainer(defaults: defaults, playGraceTicker: graceTicker)

        let sat = TestNetwork.satellite("grace-pc")
        container.network.wifi.store.remember(sat)
        container.network.wifi.refreshRemembered()
        container.controllersStore.bind(slotId: onScreenSlotId, to: sat.id)
        container.openGamepad()

        // With no live connection, Play starts the 5 s disconnect grace ticker.
        XCTAssertTrue(graceTicker.running)
        XCTAssertEqual(graceTicker.starts.last, playDisconnectGraceSeconds)
        XCTAssertEqual(container.playStore.playFacts?.linkLost, false)

        graceTicker.fire()
        XCTAssertFalse(graceTicker.running)
        XCTAssertEqual(container.playStore.playFacts?.linkLost, true)
    }

    func testAppContainerDeallocatesCleanlyAfterShutdown() throws {
        let defaults = try TestDefaults.fresh(self)
        weak var weakContainer: AppContainer?
        weak var weakPlayStore: PlaySessionStore?
        weak var weakConnectionsStore: ConnectionsStore?
        weak var weakScreen: ScreenSessionManager?

        autoreleasepool {
            let container = makeContainer(defaults: defaults)
            weakContainer = container
            weakPlayStore = container.playStore
            weakConnectionsStore = container.connectionsStore
            weakScreen = container.screen
            container.shutdown()
        }

        XCTAssertNil(weakContainer, "AppContainer must deallocate with zero retain cycles after shutdown()")
        XCTAssertNil(weakPlayStore, "PlaySessionStore must deallocate with AppContainer")
        XCTAssertNil(weakConnectionsStore, "ConnectionsStore must deallocate with AppContainer")
        XCTAssertNil(weakScreen, "ScreenSessionManager must deallocate with AppContainer")
    }

    func testActivePictureFactsDoesNotObservePlayOverlayMutations() throws {
        let defaults = try TestDefaults.fresh(self)
        let container = makeContainer(defaults: defaults)
        defer { container.shutdown() }

        let invalidated = Mutex(false)
        withObservationTracking {
            _ = container.playStore.activePictureFacts
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        container.playStore.performOverlay(.summon(initialFocus: nil))
        XCTAssertFalse(
            invalidated.withLock { $0 },
            "activePictureFacts must stay isolated from PlayOverlayController mutations"
        )
    }
}
