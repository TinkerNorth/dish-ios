// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// The facts the shell draws, each slice from the stores it needs and no
/// other, so a page that reads one re-renders for that slice alone; the
/// whole is for the pages that read across them.
package extension AppModel {

    var controllersFacts: ControllersFacts {
        ControllersFacts(
            controllers: controllerFacts,
            attachedPads: attachedPadFacts,
            apply: applyFact,
            deadzones: pads.deadzones.state,
            port: devicePort
        )
    }

    var connectionsFacts: ConnectionsFacts {
        ConnectionsFacts(
            paired: pairedFacts,
            found: foundFacts,
            scanning: isScanningOrDiscovering,
            localNetwork: localNetwork.status,
            localNetworkPrimed: onboarding.state.localNetworkPrimed,
            now: clock.state,
            addedByAddress: addedByAddressFact,
            addedMoonlightByAddress: addedMoonlightByAddressFact,
            networkPath: reachability.status
        )
    }

    var sessionFacts: SessionFacts {
        let all = liveSessions
        return SessionFacts(session: sessionFact, sessions: all, lowPower: lowPower.state, dimDrift: dimDrift.state)
    }

    var preferencesFacts: PreferencesFacts {
        let streaming = streaming.state
        return PreferencesFacts(
            deviceName: device.state,
            keepScreenOn: streaming.keepScreenOn,
            dimAfter: streaming.dimAfter,
            appearance: appearance.state,
            crashReportingEnabled: streaming.crashReportingEnabled
        )
    }

    /// The global switches above every pad's own.
    var forwardingFacts: ForwardingFlags {
        pads.features.flags
    }

    /// Where Steam Controllers over Bluetooth stand.
    var steamBluetoothFacts: SteamBluetoothStatus {
        steamBluetoothStatus(enabled: pads.steamSetting.enabled, radio: pads.steam.radio)
    }

    var supportFacts: SupportFacts {
        supportSource.state
    }

    var diagnosticsFacts: DiagnosticsFacts {
        DiagnosticsFacts(snapshot: diagnostics.state, events: diagnosticsLog.state)
    }

    /// Minute-granularity wall clock alone, for pages that format relative
    /// "last seen" times without subscribing to discovery or reachability slices.
    var clockNow: Date {
        clock.state
    }

    /// Local Network permission status alone, for Diagnostics without reading `shellFacts`.
    var localNetworkStatus: LocalNetworkStatus {
        localNetwork.status
    }

    /// Physical wired port of this device alone, for Diagnostics without reading `controllersFacts`.
    var hardwarePort: DevicePort {
        devicePort
    }

    var shellFacts: ShellFacts {
        ShellFacts(
            controllers: controllersFacts,
            connections: connectionsFacts,
            session: sessionFacts,
            preferences: preferencesFacts,
            setup: setup,
            support: supportFacts,
            play: playFacts,
            diagnostics: diagnosticsFacts,
            forwarding: forwardingFacts,
            steamBluetooth: steamBluetoothFacts,
            controllerDb: controllerDbFacts
        )
    }
}
