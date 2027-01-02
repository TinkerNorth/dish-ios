// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Synchronization
@testable import DishEngine

/// A wake sender that records what it was asked and answers at once.
final class FakeWakePacketSender: WakePacketSending {
    struct Request: Equatable, Sendable {
        let mac: String
        let ip: String?
    }

    private let state: Mutex<(requests: [Request], answer: Bool)>

    /// `woke` is what every wake reports: whether the PC came up.
    init(woke: Bool = true) {
        state = Mutex(([], woke))
    }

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

/// A container over in-memory fakes whose timers the test fires by hand and
/// whose settings live in the test's own `defaults`.
@MainActor
func makeCoordinatorTestContainer(
    defaults: UserDefaults,
    applyBudgetTicker: ManualTicker = ManualTicker(),
    playGraceTicker: ManualTicker = ManualTicker(),
    streamDebounceTicker: ManualTicker = ManualTicker(),
    diagnosticsTicker: ManualTicker = ManualTicker(),
    source: FakeControllerSource = FakeControllerSource(slots: [SatelliteModelFixture.pad]),
    wakeSender: any WakePacketSending = FakeWakePacketSender(),
    pasteboard: any Pasteboard = InertPasteboard()
) -> AppContainer {
    AppContainer(
        onboarding: OnboardingPreferenceStore(defaults: defaults),
        appearance: AppearancePreferenceStore(defaults: defaults),
        device: DevicePreferenceStore(defaults: defaults),
        streaming: StreamingPreferenceStore(defaults: defaults),
        streamSettings: StreamSettingsStores(defaults: defaults),
        padArrange: PadArrangeStore(defaults: defaults),
        clock: ClockSource(ticker: ManualTicker(), now: Date.init),
        localNetwork: RecordedLocalNetworkAccess(),
        pads: ControllerStack(source: source, defaults: defaults),
        network: TestNetwork.stack(defaults: defaults),
        tips: RecordedTipStore(shelf: .success([])),
        motionSensor: FakeMotionSensor(),
        resendTicker: ManualTicker(),
        controllerDb: .offline(defaults: defaults),
        seams: AppContainerSeams(
            diagnostics: DiagnosticsSource(ticker: diagnosticsTicker),
            pasteboard: pasteboard,
            lowPowerTicker: ManualTicker(),
            dimDriftTicker: ManualTicker(),
            applyBudgetTicker: applyBudgetTicker,
            playGraceTicker: playGraceTicker,
            streamDebounceTicker: streamDebounceTicker,
            overlayTicker: ManualTicker(),
            makeTicker: ManualTickers().make,
            wakeSender: wakeSender
        )
    )
}

/// A convenience-init container over in-memory keys, pins, scripted discovery,
/// fake tips and fake sensors, so tests exercising `AppContainer`'s wiring
/// never touch the keychain, disk pins, StoreKit or the LAN.
@MainActor
func makeIsolatedContainer(
    defaults: UserDefaults,
    localNetwork: (any LocalNetworkAccess)? = RecordedLocalNetworkAccess(),
    tips: any TipStore = RecordedTipStore(shelf: .success([])),
    controllerSource: (any ControllerSource)? = FakeControllerSource(),
    motionSensor: any MotionSensor = FakeMotionSensor(),
    resendTicker: any Ticker = ManualTicker(),
    deviceKind: DeviceKind = .phone,
    steamRadio: @escaping SteamRadioFactory = { FakeSteamRadios().make($0, $1) },
    steamClock: (any SteamClock)? = ManualSteamClock(),
    seams: AppContainerSeams = AppContainerSeams(wakeSender: FakeWakePacketSender())
) -> AppContainer {
    AppContainer(
        defaults: defaults,
        clock: ClockSource(ticker: ManualTicker(), now: Date.init),
        localNetwork: localNetwork,
        keyStore: InMemoryKeyStore(),
        pins: CertPins(file: nil),
        networkOptions: .isolated,
        tips: tips,
        controllerSource: controllerSource,
        motionSensor: motionSensor,
        resendTicker: resendTicker,
        deviceKind: deviceKind,
        steamRadio: steamRadio,
        steamClock: steamClock,
        controllerDbTicker: ManualTicker(),
        seams: seams
    )
}

extension NetworkStack {
    /// A satellite in the pool whose session state the test sets by hand
    /// (`setSessionState`), with no client behind it.
    func poolSatellite(_ machineId: String) -> WifiConnection {
        let server = TestNetwork.satellite(machineId)
        wifi.store.setSharedKey(String(repeating: "a1", count: 32), for: server.id)
        wifi.store.remember(server)
        wifi.refreshRemembered()
        return wifi.pooledConnection(for: server)
    }
}

extension AppContainer {
    func poolSatellite(_ machineId: String) -> WifiConnection {
        network.poolSatellite(machineId)
    }
}
