// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController

/// MSG_BATTERY is a fixed 30 s cadence; the first sample waits for the
/// controller-add to settle.
let kBatteryPollIntervalSec = 30
let kBatteryFirstReportDelaySec = 1
/// `GCDeviceBattery` has no change notification, so a charging transition
/// is caught by this faster read-only poll.
let kBatteryStateWatchIntervalSec = 3

/// What the battery cadence does at one second of a pad's attachment.
enum BatteryPoll: Equatable {
    /// The steady 30 s sample: always forwarded, an unchanged value too.
    case steady
    /// The charging-state watch: forwarded only when the state changed.
    case watch
}

/// The steady sample one second after the attach and every 30 s after it;
/// the watch every 3 s from just past the first sample, so the first
/// sample has set the state it compares against.
func batteryPoll(secondsSinceAttach seconds: Int) -> BatteryPoll? {
    let sinceFirst = seconds - kBatteryFirstReportDelaySec
    guard sinceFirst >= 0 else { return nil }
    if sinceFirst % kBatteryPollIntervalSec == 0 {
        return .steady
    }
    let watching = sinceFirst >= kBatteryStateWatchIntervalSec && sinceFirst % kBatteryStateWatchIntervalSec == 0
    return watching ? .watch : nil
}

/// A controller's own `GCDeviceBattery` as a reading: `level` 0...1 to a
/// percentage, a negative level (unknown) to none.
func batteryReading(level: Float, state: GCDeviceBattery.State) -> BatteryReading {
    BatteryReading(level: batteryPercent(level), state: batteryChargeState(state))
}

func batteryChargeState(_ state: GCDeviceBattery.State) -> BatteryChargeState {
    switch state {
    case .discharging: .discharging
    case .charging: .charging
    case .full: .full
    case .unknown: .unknown
    @unknown default: .unknown
    }
}

/// Owns the per-controller 1 Hz battery poll cadence, weighing each pad's
/// battery against the device's battery (`routeBattery`) and publishing updates.
@MainActor
final class ControllerBatteryMonitor {
    private let ticker: any Ticker
    private let deviceBattery: any DeviceBattery
    private let processor: GamepadInputProcessor
    private var clocks: [String: Int] = [:]
    private var lastState: [String: BatteryChargeState] = [:]

    init(
        ticker: any Ticker,
        deviceBattery: any DeviceBattery,
        processor: GamepadInputProcessor
    ) {
        self.ticker = ticker
        self.deviceBattery = deviceBattery
        self.processor = processor
    }

    isolated deinit {
        ticker.stop()
    }

    func start(
        deviceId: String,
        controllerFor: @escaping @MainActor (String) -> GCController?,
        onDisplayBattery: @escaping @MainActor (String, BatteryReading) -> Void
    ) {
        clocks[deviceId] = 0
        lastState.removeValue(forKey: deviceId)
        guard clocks.count == 1 else { return }
        ticker.start(every: 1) { [weak self] in
            self?.tick(controllerFor: controllerFor, onDisplayBattery: onDisplayBattery)
        }
    }

    func stop(deviceId: String) {
        clocks.removeValue(forKey: deviceId)
        lastState.removeValue(forKey: deviceId)
        guard clocks.isEmpty else { return }
        ticker.stop()
    }

    func stopAll() {
        clocks.removeAll()
        lastState.removeAll()
        ticker.stop()
    }

    func emit(
        deviceId: String,
        controller: GCController?,
        poll: BatteryPoll,
        onDisplayBattery: (BatteryReading) -> Void
    ) {
        guard let controller else { return }
        let pad = controller.battery.map { batteryReading(level: $0.batteryLevel, state: $0.batteryState) }
        forward(deviceId: deviceId, pad: pad, poll: poll, onDisplayBattery: onDisplayBattery)
    }

    func forward(
        deviceId: String,
        pad: BatteryReading?,
        poll: BatteryPoll,
        onDisplayBattery: (BatteryReading) -> Void
    ) {
        let routed = routeBattery(pad: pad, device: deviceBattery.reading)
        guard let sent = batteryToSend(routed.wire, poll: poll, lastState: lastState[deviceId]) else { return }
        lastState[deviceId] = sent.state
        if let display = routed.display {
            onDisplayBattery(display)
        }
        processor.publishBattery(deviceId: deviceId, reading: sent)
    }

    private func tick(
        controllerFor: (String) -> GCController?,
        onDisplayBattery: (String, BatteryReading) -> Void
    ) {
        for (deviceId, seconds) in clocks {
            let next = seconds + 1
            clocks[deviceId] = next
            guard let poll = batteryPoll(secondsSinceAttach: next) else { continue }
            emit(deviceId: deviceId, controller: controllerFor(deviceId), poll: poll) { reading in
                onDisplayBattery(deviceId, reading)
            }
        }
    }
}
