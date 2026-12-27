// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// The line under a Function row: Motion status or `"Off in Settings"`.
struct MotionRowStatus: Equatable {
    let text: String
    let warns: Bool

    var color: Color {
        warns ? DishTheme.warning : DishTheme.muted
    }
}

func motionRowStatus(_ state: MotionIndicatorState, words: L10n = .app) -> MotionRowStatus {
    switch state {
    case .unavailable: MotionRowStatus(text: words.motionNoGyroscope, warns: false)
    case .userDisabled: MotionRowStatus(text: words.motionTurnedOff, warns: false)
    case .notForwarded: MotionRowStatus(text: words.motionNotSent, warns: false)
    case .noHostSink: MotionRowStatus(text: words.motionHostCannotReceive, warns: true)
    case .backendBroken: MotionRowStatus(text: words.motionServerCannotDeliver, warns: true)
    case .forwarding: MotionRowStatus(text: words.motionStreaming, warns: false)
    }
}

func motionIndicator(_ controller: ControllerFact, switchOn: Bool) -> MotionIndicatorState {
    motionIndicatorFor(MotionIndicatorInputs(
        hasGyro: true,
        userEnabled: switchOn,
        carriesOnConnection: controller.motion.carries,
        hostHasSinkForType: controller.motion.status?.sinkSupportedForType ?? true,
        backendOk: controller.motion.status?.backendOk ?? true
    ))
}

/// One switch of THIS CONTROLLER › Functions.
struct ControllerFunctionRowState: Equatable, Identifiable {
    let feature: SlotSwitch
    let symbol: String
    let title: String
    let isOn: Bool
    let disabledBySettings: Bool
    let status: MotionRowStatus?

    var id: SlotSwitch {
        feature
    }
}

/// One choice of Trackpads.
struct TrackpadOptionState: Equatable, Identifiable {
    let pick: TouchpadPick
    let title: String

    var id: TouchpadPick {
        pick
    }
}

/// FUNCTIONS › Trackpads: a Steam Controller's pick, in place of the Touchpad switch.
struct TrackpadsRowState: Equatable {
    let title: String
    let symbol: String
    let selection: TouchpadPick
    let options: [TrackpadOptionState]
    let disabledBySettings: Bool
    let disabledReason: String?
}

/// FUNCTIONS › Light bar: per-controller `Follow game` / `Off` picker symmetric
/// with Settings §3 global Light bar master switch (D-88).
struct ControllerLightbarRowState: Equatable {
    let title: String
    let symbol: String
    let selection: LightbarMode
    let options: [LightBarOptionState]
    let disabledBySettings: Bool
    let disabledReason: String?
}

/// FUNCTIONS: the switches the pad has the hardware for, its Light bar picker,
/// and a Steam Controller's trackpads.
struct ControllerFunctionsState: Equatable {
    let title: String
    let rows: [ControllerFunctionRowState]
    let lightbar: ControllerLightbarRowState?
    let trackpads: TrackpadsRowState?
}

/// One rate of TELEMETRY: the stream and its rate.
struct TelemetryRowState: Equatable, Identifiable {
    let id: String
    let label: String
    let value: String
}

struct ControllerTelemetryState: Equatable {
    let title: String
    let rows: [TelemetryRowState]
}

func controllerOffers(_ actions: RowActionsState<ControllerAction>) -> ControllerOffers {
    ControllerOffers(
        strip: actions.actions.isEmpty ? nil : actions.actions,
        unbind: actions.destructive.first
    )
}

func updatingLine(_ controller: ControllerFact, words: L10n = .app) -> String? {
    guard controller.destination?.updating == true else { return nil }
    return words.updating
}

func controllerSubtitle(_ controller: ControllerFact, port: DevicePort, words: L10n) -> String {
    let battery = [controller.batteryPercent.map(words.batteryLevel)].compactMap(\.self)
    return (battery + [linkWord(controller.link, port: port, words: words)]).joined(separator: lineSeparator)
}

func hasDeadZones(_ link: ControllerLink) -> Bool {
    switch link {
    case .usbC, .bluetooth: true
    case .onScreen: false
    }
}

func hasBenchTests(_ controller: ControllerFact) -> Bool {
    guard controller.supported, controller.connected else { return false }
    switch controller.link {
    case .usbC, .bluetooth: return true
    case .onScreen: return false
    }
}

func telemetryState(
    forId id: String,
    controllers: [ControllerFact],
    readings: [PadDiagnostics],
    words: L10n = .app
) -> ControllerTelemetryState? {
    guard let controller = controllers.first(where: { $0.id == id }) else { return nil }
    return telemetryState(controller, readings: readings, words: words)
}

func telemetryState(_ controller: ControllerFact, readings: [PadDiagnostics], words: L10n) -> ControllerTelemetryState? {
    guard let reading = readings.first(where: { $0.controller.id == controller.id }), reading.reports > 0 else { return nil }
    let has = Set(controller.features.map(\.feature))
    let gamepad = TelemetryRowState(id: "gamepad", label: words.gamepad, value: words.hertz(reading.rates.reportHz))
    let motion = TelemetryRowState(id: "motion", label: words.setupMotion, value: words.hertz(reading.rates.motionHz))
    let touch = TelemetryRowState(id: "touch", label: words.touch, value: words.hertz(reading.rates.touchHz))
    let rows = [gamepad] + (has.contains(.motion) ? [motion] : []) + (has.contains(.touchpad) ? [touch] : [])
    return ControllerTelemetryState(title: words.telemetry, rows: rows)
}

func statusLine(_ controller: ControllerFact, port: DevicePort, words: L10n) -> String {
    let battery = [controller.batteryPercent.map(words.batteryPercent)].compactMap(\.self)
    let parts = [linkWord(controller.link, port: port, words: words), padFamilyName(controller.family, words: words)] + battery
    return parts.joined(separator: lineSeparator)
}

func controllerFunctionsSection(
    _ controller: ControllerFact,
    forwarding: ForwardingFlags,
    words: L10n
) -> ControllerFunctionsState? {
    let toggleFeatures = controller.features.filter { $0.feature != .lightbar }
    let rows = toggleFeatures.map { functionRow($0, of: controller, forwarding: forwarding, words: words) }
    let lightbarFact = controller.features.first { $0.feature == .lightbar }
    let lightbar = lightbarFact.map { lightbarRow($0, forwarding: forwarding, words: words) }
    let trackpads = trackpadsRow(controller.trackpads, forwarding: forwarding, words: words)
    guard !rows.isEmpty || lightbar != nil || trackpads != nil else { return nil }
    return ControllerFunctionsState(title: words.functions, rows: rows, lightbar: lightbar, trackpads: trackpads)
}

private func lightbarRow(
    _ fact: ControllerFeatureFact,
    forwarding: ForwardingFlags,
    words: L10n
) -> ControllerLightbarRowState {
    let disabled = !forwarding.lightbar
    let mode: LightbarMode = (!disabled && fact.enabled) ? .followGame : .off
    return ControllerLightbarRowState(
        title: words.lightBar,
        symbol: functionSymbol(.lightbar),
        selection: mode,
        options: LightbarMode.allCases.map { LightBarOptionState(mode: $0, title: lightbarModeText($0, words: words)) },
        disabledBySettings: disabled,
        disabledReason: disabled ? words.offInSettings : nil
    )
}

private func functionRow(
    _ fact: ControllerFeatureFact,
    of controller: ControllerFact,
    forwarding: ForwardingFlags,
    words: L10n
) -> ControllerFunctionRowState {
    let disabledBySettings = isFeatureDisabledBySettings(fact.feature, forwarding: forwarding)
    let status: MotionRowStatus? = if disabledBySettings {
        MotionRowStatus(text: words.offInSettings, warns: false)
    } else {
        motionStatus(fact, of: controller, words: words)
    }
    return ControllerFunctionRowState(
        feature: fact.feature,
        symbol: functionSymbol(fact.feature),
        title: functionTitle(fact.feature, words: words),
        isOn: !disabledBySettings && fact.enabled,
        disabledBySettings: disabledBySettings,
        status: status
    )
}

private func isFeatureDisabledBySettings(_ feature: SlotSwitch, forwarding: ForwardingFlags) -> Bool {
    switch feature {
    case .motion: !forwarding.motion
    case .rumble: !forwarding.rumble
    case .lightbar: !forwarding.lightbar
    case .touchpad: !forwarding.touchpad
    case .triggerEffects, .playerLeds: false
    }
}

private func trackpadsRow(
    _ fact: TrackpadsFact?,
    forwarding: ForwardingFlags,
    words: L10n
) -> TrackpadsRowState? {
    guard let fact else { return nil }
    let disabled = !forwarding.touchpad
    return TrackpadsRowState(
        title: words.trackpads,
        symbol: functionSymbol(.touchpad),
        selection: disabled ? .off : fact.pick,
        options: fact.choices.map { TrackpadOptionState(pick: $0, title: trackpadPickText($0, words: words)) },
        disabledBySettings: disabled,
        disabledReason: disabled ? words.offInSettings : nil
    )
}

private func motionStatus(_ fact: ControllerFeatureFact, of controller: ControllerFact, words: L10n) -> MotionRowStatus? {
    switch fact.feature {
    case .motion: motionRowStatus(motionIndicator(controller, switchOn: fact.enabled), words: words)
    case .rumble, .triggerEffects, .lightbar, .playerLeds, .touchpad: nil
    }
}
