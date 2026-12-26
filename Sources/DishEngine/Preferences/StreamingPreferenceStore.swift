// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernel
import Foundation

/// What Dish does with the screen while it forwards a controller, plus
/// opt-in diagnostics preferences (D-72: crash reporting defaults off).
package struct StreamingPreferences: Equatable {
    package var keepScreenOn: Bool
    package var dimAfter: DimDelay
    package var crashReportingEnabled: Bool
    package var playTelemetryHudEnabled: Bool

    package init(
        keepScreenOn: Bool,
        dimAfter: DimDelay,
        crashReportingEnabled: Bool = false,
        playTelemetryHudEnabled: Bool = false
    ) {
        self.keepScreenOn = keepScreenOn
        self.dimAfter = dimAfter
        self.crashReportingEnabled = crashReportingEnabled
        self.playTelemetryHudEnabled = playTelemetryHudEnabled
    }
}

/// Keep screen on, Dim screen after, crash-reporting opt-in, and D-96 opt-in
/// Play Telemetry HUD toggle, over `UserDefaults`. A missing or unknown stored
/// value reads as the fresh-install one; the setters are idempotent.
@MainActor
package final class StreamingPreferenceStore {
    static let keepScreenOnKey = "keep_screen_on"
    static let dimAfterKey = "dim_after_seconds"
    static let crashReportingKey = "crash_reporting_enabled"
    package static let playTelemetryHudKey = "play_telemetry_hud_enabled"
    /// A fresh install's values, and what an unreadable stored value reads as.
    static let fallback = StreamingPreferences(
        keepScreenOn: true,
        dimAfter: .twentySeconds,
        crashReportingEnabled: false,
        playTelemetryHudEnabled: false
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
        let telemetryHud = defaults.object(forKey: Self.playTelemetryHudKey) as? Bool ?? Self.fallback.playTelemetryHudEnabled
        source = StateSource(
            initial: StreamingPreferences(
                keepScreenOn: keepScreenOn,
                dimAfter: dimAfter,
                crashReportingEnabled: crashReporting,
                playTelemetryHudEnabled: telemetryHud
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
                playTelemetryHudEnabled: $0.playTelemetryHudEnabled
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
                playTelemetryHudEnabled: $0.playTelemetryHudEnabled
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
                playTelemetryHudEnabled: $0.playTelemetryHudEnabled
            )
        }
    }

    package func setPlayTelemetryHudEnabled(_ enabled: Bool) {
        guard enabled != state.playTelemetryHudEnabled else { return }
        defaults.set(enabled, forKey: Self.playTelemetryHudKey)
        source.updateState {
            StreamingPreferences(
                keepScreenOn: $0.keepScreenOn,
                dimAfter: $0.dimAfter,
                crashReportingEnabled: $0.crashReportingEnabled,
                playTelemetryHudEnabled: enabled
            )
        }
    }
}
