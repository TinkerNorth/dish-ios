// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation
import Synchronization
import XCTest
@testable import DishEngine

/// Deterministic sub-millisecond unit tests for Layer-3 domain coordinators
/// (`StreamSettingsCoordinator`, `WakeOnLanCoordinator`, `BindingApplyCoordinator`,
/// `PlaySurfaceCoordinator`) exercising injectable `Ticker` and `WakePacketSending` seams.
@MainActor
final class CoordinatorsUnitTests: XCTestCase {

    func testStreamSettingsDebounceCoalescesViaManualTickerAndCancelsCleanly() throws {
        let defaults = try TestDefaults.fresh(self)
        let debounceTicker = ManualTicker()
        let container = makeCoordinatorTestContainer(defaults: defaults, streamDebounceTicker: debounceTicker)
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
        let container = makeCoordinatorTestContainer(defaults: defaults)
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
        XCTAssertEqual(container.perPcSparseSettings(for: pcId).frameRate, .fps120)
        XCTAssertNil(container.perPcSparseSettings(for: pcId).audio)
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
        let container = makeCoordinatorTestContainer(defaults: defaults, wakeSender: fakeWake)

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
        XCTAssertTrue(container.hasDualProtocolPeer(for: sat.id))
        XCTAssertTrue(container.hasDualProtocolPeer(for: mlHost.id))

        container.connectionsStore.wakePc(sat.id)
        XCTAssertTrue(container.isWakingPc(sat.id), "the PC is waking from the press on")
        while container.isWakingPc(sat.id) {
            await nextChange(ofWakingPcsIn: container.connectionsStore)
        }
        XCTAssertEqual(fakeWake.requests, [.init(mac: "AA:BB:CC:DD:EE:FF", ip: "192.168.1.50")])
    }

    /// Suspends until the waking set is about to change: the wake's own end
    /// is what the test waits for, however many turns the sender takes.
    private func nextChange(ofWakingPcsIn store: ConnectionsStore) async {
        await withCheckedContinuation { continuation in
            withObservationTracking {
                _ = store.wakingPcIds
            } onChange: {
                continuation.resume()
            }
        }
    }

    func testBindingApplyCoordinatorUsesInjected15SecondBudgetTicker() throws {
        let defaults = try TestDefaults.fresh(self)
        let budgetTicker = ManualTicker()
        let container = makeCoordinatorTestContainer(defaults: defaults, applyBudgetTicker: budgetTicker)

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

    /// A run that failed is moot once the person reaches for the PC again,
    /// or once the host carries the pad after all: its word goes and the
    /// rows read the link. Each state is reached through the run's own
    /// events: the budget spent, the host's refusal, a new run.
    func testAFailedRunsWordGoesWhenThePCIsReachedForOrCarriesThePad() throws {
        let budgetTicker = ManualTicker()
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self), applyBudgetTicker: budgetTicker)
        defer { container.shutdown() }
        let pcId = container.poolSatellite("apply-word").id
        let pad = SatelliteModelFixture.pad.id

        container.controllersStore.bind(slotId: pad, to: pcId)
        budgetTicker.fire()
        XCTAssertEqual(container.bindingProgress, .failed(.hostUnreachable))
        container.slotConfirmed(connectionId: "other", slotId: pad)
        XCTAssertEqual(container.bindingProgress, .failed(.hostUnreachable), "another PC's word is not this run's")
        container.slotConfirmed(connectionId: pcId, slotId: pad)
        XCTAssertEqual(container.bindingProgress, .idle)

        container.controllersStore.bind(slotId: pad, to: pcId)
        container.slotRefused(pad)
        XCTAssertEqual(container.bindingProgress, .failed(.rejected))
        container.dismissFailedApply(on: "other")
        XCTAssertEqual(container.bindingProgress, .failed(.rejected))
        container.dismissFailedApply(on: pcId)
        XCTAssertEqual(container.bindingProgress, .idle)

        container.controllersStore.bind(slotId: pad, to: pcId)
        XCTAssertEqual(container.bindingProgress, .running(.binding))
        container.dismissFailedApply(on: pcId)
        XCTAssertEqual(container.bindingProgress, .running(.binding), "a run under way keeps its word")
        XCTAssertTrue(applyEndedFailed(.failed(.padGone)))
        XCTAssertFalse(applyEndedFailed(.done))
    }

    func testPlaySurfaceCoordinatorUsesInjected5SecondGraceTicker() throws {
        let defaults = try TestDefaults.fresh(self)
        let graceTicker = ManualTicker()
        let container = makeCoordinatorTestContainer(defaults: defaults, playGraceTicker: graceTicker)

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

    /// Nothing calls `shutdown()` in production, so a container must go
    /// without it, even while its timers are armed.
    func testAppContainerDeallocatesWithItsTimersArmedAndWithoutShutdown() throws {
        let defaults = try TestDefaults.fresh(self)
        let graceTicker = ManualTicker()
        let debounceTicker = ManualTicker()
        weak var weakContainer: AppContainer?
        weak var weakPlayStore: PlaySessionStore?
        weak var weakConnectionsStore: ConnectionsStore?
        weak var weakScreen: ScreenSessionManager?

        autoreleasepool {
            let container = makeCoordinatorTestContainer(
                defaults: defaults,
                playGraceTicker: graceTicker,
                streamDebounceTicker: debounceTicker
            )
            weakContainer = container
            weakPlayStore = container.playStore
            weakConnectionsStore = container.connectionsStore
            weakScreen = container.screen
            let played = container.poolSatellite("leak-probe")
            _ = container.network.hub.bind(slotId: onScreenSlotId, connectionId: played.id, capabilities: .none, emulateAs: .xboxWireless)
            played.setSessionState(.live)
            container.openGamepad()
            played.setSessionState(.faltering)
            played.onClientChanged?()
            container.network.moonlight.activeVideoHostId = "pc-leak"
            container.playStore.performQuickSettings(.updateDebounced { $0.bitrate = .mbps50 })
            container.connectionsStore.pageAppeared(.connections)
        }

        XCTAssertTrue(graceTicker.running, "the play grace was armed")
        XCTAssertTrue(debounceTicker.running, "the debounce was armed")
        XCTAssertNil(weakContainer, "AppContainer must deallocate with zero retain cycles")
        XCTAssertNil(weakPlayStore, "PlaySessionStore must deallocate with AppContainer")
        XCTAssertNil(weakConnectionsStore, "ConnectionsStore must deallocate with AppContainer")
        XCTAssertNil(weakScreen, "ScreenSessionManager must deallocate with AppContainer")
    }

    func testActivePictureFactsDoesNotObservePlayOverlayMutations() throws {
        let defaults = try TestDefaults.fresh(self)
        let container = makeCoordinatorTestContainer(defaults: defaults)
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
