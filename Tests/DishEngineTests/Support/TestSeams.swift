// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
@testable import DishEngine

/// A real timer, for the suites that meet a satellite or a host over real
/// sockets and wait for what it answers. The unit suites hand in a `ManualTicker`.
@MainActor
func liveTicker() -> any Ticker {
    TimerTicker(mode: .common)
}

/// Every ticker an owner asks its factory for, in the order it asked, each
/// fired by hand.
@MainActor
final class ManualTickers {
    private(set) var made: [ManualTicker] = []

    func make() -> any Ticker {
        let ticker = ManualTicker()
        made.append(ticker)
        return ticker
    }

    /// The tickers running now with `seconds` as their interval.
    func running(every seconds: TimeInterval) -> [ManualTicker] {
        made.filter { $0.running && $0.starts.last == seconds }
    }
}

extension WifiConnectionManager {
    /// The pool over real timers.
    convenience init(
        store: ConnectionStore,
        deviceName: @escaping @MainActor () -> String,
        approvalPolling: ApprovalPolling = .standard,
        discovery: DiscoveryPaths = .scripted([]),
        now: @escaping @MainActor () -> Date = Date.init,
        tickIntervalNs: UInt64 = 1_000_000_000
    ) {
        self.init(
            store: store,
            deviceName: deviceName,
            approvalPolling: approvalPolling,
            discovery: discovery,
            now: now,
            tickIntervalNs: tickIntervalNs,
            makeTicker: liveTicker
        )
    }
}

extension ScreenSessionManager {
    /// The session manager over real timers and the hardware of the machine
    /// the tests run on.
    convenience init(
        restGateway: any ScreenRestGateway,
        hostBridge: any ScreenHostBridge = InertScreenHostBridge(),
        nowPlaying: any NowPlayingControlling = defaultNowPlayingController(),
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.init(
            restGateway: restGateway,
            hostBridge: hostBridge,
            nowPlaying: nowPlaying,
            audioOutput: SystemAudioOutputInfoProvider(),
            hardwareCaps: SystemHardwareCapabilitiesProvider(),
            now: now,
            makeTicker: liveTicker
        )
    }

    convenience init(wifi: WifiConnectionManager, nowPlaying: any NowPlayingControlling) {
        self.init(restGateway: wifi.screenRestGateway, nowPlaying: nowPlaying)
    }

    /// A session manager no PC answers: a fake gateway, a stereo device that
    /// decodes H.264 alone and timers nothing fires.
    static func quiet(gateway: FakeScreenRestGateway = FakeScreenRestGateway()) -> ScreenSessionManager {
        ScreenSessionManager(
            restGateway: gateway,
            audioOutput: FakeAudioOutput(channels: 2, deviceName: ""),
            hardwareCaps: FakeHardwareCaps(codecs: ["h264"], chroma444: false),
            makeTicker: ManualTickers().make
        )
    }
}

extension ControllerStack {
    /// Every store over the same defaults, with Steam Controllers nothing switches on.
    init(source: any ControllerSource, defaults: UserDefaults) {
        let steam = SteamBluetoothPads(processor: source.processor, feedback: source.feedback, batteryTicker: ManualTicker())
        self.init(source: source, defaults: defaults, steam: steam)
    }
}
