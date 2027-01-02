// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Optional dependency overrides for `AppContainer` construction (production scenes
/// pass system seams; headless unit tests pass deterministic in-memory fakes).
@MainActor
package struct AppContainerSeams {
    package var diagnostics: DiagnosticsSource
    package var pasteboard: any Pasteboard
    package var devicePort: DevicePort
    package var lowPowerTicker: any Ticker
    package var dimDriftTicker: any Ticker
    package var applyBudgetTicker: any Ticker
    package var playGraceTicker: any Ticker
    package var streamDebounceTicker: any Ticker
    package var overlayTicker: any Ticker
    package var makeTicker: TickerFactory
    package var hardwareCaps: any HardwareCapabilitiesProviding
    package var audioOutput: any AudioOutputInfoProviding
    package var reachability: any NetworkReachability
    package var deviceBattery: any DeviceBattery
    package var batteryTicker: any Ticker
    package var identity: DeviceIdentity
    package var mailer: any DiagnosticsMailer
    package var diagnosticsFolder: URL
    package var deviceConditions: any DeviceConditions
    package var benchTicker: any Ticker
    package var benchClock: any BenchClock
    package var phoneHaptics: Bool
    package var nowPlaying: any NowPlayingControlling
    package var wakeSender: any WakePacketSending
    package var now: @MainActor () -> Date

    package init(
        diagnostics: DiagnosticsSource = DiagnosticsSource(ticker: TimerTicker()),
        pasteboard: any Pasteboard = InertPasteboard(),
        devicePort: DevicePort = .usbC,
        lowPowerTicker: any Ticker = TimerTicker(),
        dimDriftTicker: any Ticker = TimerTicker(),
        applyBudgetTicker: any Ticker = TimerTicker(mode: .common),
        playGraceTicker: any Ticker = TimerTicker(mode: .common),
        streamDebounceTicker: any Ticker = TimerTicker(mode: .common),
        overlayTicker: any Ticker = TimerTicker(),
        makeTicker: @escaping TickerFactory = { TimerTicker(mode: .common) },
        hardwareCaps: any HardwareCapabilitiesProviding = InertHardwareCapabilitiesProvider(),
        audioOutput: any AudioOutputInfoProviding = InertAudioOutputInfoProvider(),
        reachability: any NetworkReachability = InertNetworkReachability(),
        deviceBattery: any DeviceBattery = InertDeviceBattery(),
        batteryTicker: any Ticker = TimerTicker(),
        identity: DeviceIdentity = .unknown,
        mailer: any DiagnosticsMailer = InertDiagnosticsMailer(),
        diagnosticsFolder: URL = defaultDiagnosticsFolder(),
        deviceConditions: any DeviceConditions = InertDeviceConditions(),
        benchTicker: any Ticker = TimerTicker(mode: .common),
        benchClock: any BenchClock = SystemBenchClock(),
        phoneHaptics: Bool = false,
        nowPlaying: any NowPlayingControlling = InertNowPlayingController(),
        wakeSender: any WakePacketSending = InertWakePacketSender(),
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.diagnostics = diagnostics
        self.pasteboard = pasteboard
        self.devicePort = devicePort
        self.lowPowerTicker = lowPowerTicker
        self.dimDriftTicker = dimDriftTicker
        self.applyBudgetTicker = applyBudgetTicker
        self.playGraceTicker = playGraceTicker
        self.streamDebounceTicker = streamDebounceTicker
        self.overlayTicker = overlayTicker
        self.makeTicker = makeTicker
        self.hardwareCaps = hardwareCaps
        self.audioOutput = audioOutput
        self.reachability = reachability
        self.deviceBattery = deviceBattery
        self.batteryTicker = batteryTicker
        self.identity = identity
        self.mailer = mailer
        self.diagnosticsFolder = diagnosticsFolder
        self.deviceConditions = deviceConditions
        self.benchTicker = benchTicker
        self.benchClock = benchClock
        self.phoneHaptics = phoneHaptics
        self.nowPlaying = nowPlaying
        self.wakeSender = wakeSender
        self.now = now
    }

    /// Production seams wiring real hardware, audio, haptics, and Wake-on-LAN probes.
    package static func live(
        pasteboard: any Pasteboard,
        devicePort: DevicePort,
        reachability: any NetworkReachability,
        deviceBattery: any DeviceBattery,
        identity: DeviceIdentity,
        mailer: any DiagnosticsMailer,
        deviceConditions: any DeviceConditions,
        nowPlaying: any NowPlayingControlling
    ) -> AppContainerSeams {
        AppContainerSeams(
            pasteboard: pasteboard,
            devicePort: devicePort,
            hardwareCaps: SystemHardwareCapabilitiesProvider(),
            audioOutput: SystemAudioOutputInfoProvider(),
            reachability: reachability,
            deviceBattery: deviceBattery,
            identity: identity,
            mailer: mailer,
            deviceConditions: deviceConditions,
            phoneHaptics: phoneHasHaptics(),
            nowPlaying: nowPlaying,
            wakeSender: LiveWakePacketSender()
        )
    }
}
