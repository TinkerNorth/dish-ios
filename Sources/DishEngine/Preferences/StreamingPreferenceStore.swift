// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// What Dish does with the screen while it forwards a controller, plus
/// opt-in diagnostics preferences (D-72: crash reporting defaults off) and
/// D-101 `Off | Compact | Full` Telemetry HUD mode.
package struct StreamingPreferences: Equatable {
    package var keepScreenOn: Bool
    package var dimAfter: DimDelay
    package var crashReportingEnabled: Bool
    package var telemetryHudMode: TelemetryHudMode

    package var playTelemetryHudEnabled: Bool {
        telemetryHudMode.isVisible
    }

    package init(
        keepScreenOn: Bool,
        dimAfter: DimDelay,
        crashReportingEnabled: Bool = false,
        playTelemetryHudEnabled: Bool = false
    ) {
        self.keepScreenOn = keepScreenOn
        self.dimAfter = dimAfter
        self.crashReportingEnabled = crashReportingEnabled
        telemetryHudMode = playTelemetryHudEnabled ? .full : .off
    }

    package init(
        keepScreenOn: Bool,
        dimAfter: DimDelay,
        crashReportingEnabled: Bool = false,
        telemetryHudMode: TelemetryHudMode
    ) {
        self.keepScreenOn = keepScreenOn
        self.dimAfter = dimAfter
        self.crashReportingEnabled = crashReportingEnabled
        self.telemetryHudMode = telemetryHudMode
    }
}

/// Keep screen on, Dim screen after, crash-reporting opt-in, and D-96/D-101
/// Play Telemetry HUD mode (`Off | Compact | Full`), over `UserDefaults`.
@MainActor
package final class StreamingPreferenceStore {
    static let keepScreenOnKey = "keep_screen_on"
    static let dimAfterKey = "dim_after_seconds"
    static let crashReportingKey = "crash_reporting_enabled"
    package static let playTelemetryHudKey = "play_telemetry_hud_enabled"
    package static let playTelemetryHudModeKey = "play_telemetry_hud_mode"

    /// A fresh install's values, and what an unreadable stored value reads as.
    static let fallback = StreamingPreferences(
        keepScreenOn: true,
        dimAfter: .twentySeconds,
        crashReportingEnabled: false,
        telemetryHudMode: .off
    )

    private let defaults: UserDefaults
    private let source: StateSource<StreamingPreferences>

    package var state: StreamingPreferences {
        source.state
    }

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        let keepScreenOn = defaults.object(forKey: Self.keepScreenOnKey) as? Bool ?? Self.fallback.keepScreenOn
        let storedSeconds = defaults.object(forKey: Self.dimAfterKey) as? Int
        let dimAfter = storedSeconds.flatMap(DimDelay.init(rawValue:)) ?? Self.fallback.dimAfter
        let crashReporting = defaults.object(forKey: Self.crashReportingKey) as? Bool ?? Self.fallback.crashReportingEnabled
        let hudMode: TelemetryHudMode = if let rawMode = defaults.string(forKey: Self.playTelemetryHudModeKey),
                                           let parsed = TelemetryHudMode(rawValue: rawMode)
        {
            parsed
        } else if let legacy = defaults.object(forKey: Self.playTelemetryHudKey) as? Bool {
            legacy ? .full : .off
        } else {
            Self.fallback.telemetryHudMode
        }
        source = StateSource(
            initial: StreamingPreferences(
                keepScreenOn: keepScreenOn,
                dimAfter: dimAfter,
                crashReportingEnabled: crashReporting,
                telemetryHudMode: hudMode
            )
        )
    }

    package func setKeepScreenOn(_ enabled: Bool) {
        guard enabled != state.keepScreenOn else { return }
        defaults.set(enabled, forKey: Self.keepScreenOnKey)
        source.updateState {
            StreamingPreferences(
                keepScreenOn: enabled,
                dimAfter: $0.dimAfter,
                crashReportingEnabled: $0.crashReportingEnabled,
                telemetryHudMode: $0.telemetryHudMode
            )
        }
    }

    package func setDimAfter(_ delay: DimDelay) {
        guard delay != state.dimAfter else { return }
        defaults.set(delay.rawValue, forKey: Self.dimAfterKey)
        source.updateState {
            StreamingPreferences(
                keepScreenOn: $0.keepScreenOn,
                dimAfter: delay,
                crashReportingEnabled: $0.crashReportingEnabled,
                telemetryHudMode: $0.telemetryHudMode
            )
        }
    }

    package func setCrashReportingEnabled(_ enabled: Bool) {
        guard enabled != state.crashReportingEnabled else { return }
        defaults.set(enabled, forKey: Self.crashReportingKey)
        source.updateState {
            StreamingPreferences(
                keepScreenOn: $0.keepScreenOn,
                dimAfter: $0.dimAfter,
                crashReportingEnabled: enabled,
                telemetryHudMode: $0.telemetryHudMode
            )
        }
    }

    package func setTelemetryHudMode(_ mode: TelemetryHudMode) {
        guard mode != state.telemetryHudMode else { return }
        defaults.set(mode.rawValue, forKey: Self.playTelemetryHudModeKey)
        defaults.set(mode.isVisible, forKey: Self.playTelemetryHudKey)
        source.updateState {
            StreamingPreferences(
                keepScreenOn: $0.keepScreenOn,
                dimAfter: $0.dimAfter,
                crashReportingEnabled: $0.crashReportingEnabled,
                telemetryHudMode: mode
            )
        }
    }

    package func setPlayTelemetryHudEnabled(_ enabled: Bool) {
        setTelemetryHudMode(enabled ? .full : .off)
    }
}
