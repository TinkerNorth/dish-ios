// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
@testable import Dish

/// Facts for the mapper tests: the engine's defaults with one thing changed
/// at a time.
enum FactsFixture {
    /// The wall clock every fixture reads.
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let preferences = PreferencesFacts(deviceName: "", keepScreenOn: true, dimAfter: .twentySeconds, appearance: .system)

    static func shell(
        controllers: [ControllerFact] = [],
        attachedPads: [AttachedPadFact] = [],
        paired: [ConnectionFact] = [],
        found: [ConnectionFact] = [],
        scanning: Bool = false,
        session: SessionFact? = nil,
        localNetwork: LocalNetworkStatus = .unknown,
        localNetworkPrimed: Bool = true,
        preferences: PreferencesFacts = preferences,
        now: Date = now,
        setup: SetupState? = nil,
        play: PlayFacts? = nil,
        diagnostics: DiagnosticsSnapshot = DiagnosticsSnapshot(),
        diagnosticsEvents: [DiagnosticsEvent] = [],
        apply: ApplyFact? = nil,
        addedByAddress: AddedByAddressFact? = nil,
        port: DevicePort = .usbC,
        lowPower: LowPowerFact = .idle,
        controllerDb: ControllerDbFacts = .none
    ) -> ShellFacts {
        ShellFacts(
            controllers: controllers,
            attachedPads: attachedPads,
            paired: paired,
            found: found,
            scanning: scanning,
            session: session,
            localNetwork: localNetwork,
            localNetworkPrimed: localNetworkPrimed,
            preferences: preferences,
            now: now,
            setup: setup,
            play: play,
            diagnostics: diagnostics,
            diagnosticsEvents: diagnosticsEvents,
            apply: apply,
            addedByAddress: addedByAddress,
            port: port,
            lowPower: lowPower,
            controllerDb: controllerDb
        )
    }

    static func streaming(pads: Int = 3, active: Int? = nil, latencyMs: Int? = 4) -> SessionFact {
        SessionFact(pcName: "Living Room PC", pads: pads, active: active, latencyMs: latencyMs, phase: .streaming)
    }

    static func play(
        screen: PlayScreen = .gamepad,
        target: PlayTarget = .onScreen,
        destination: DestinationFact? = nil,
        emulateAs: EmulatedPad = .xboxWireless,
        rumble: Bool = true,
        motion: Bool = true,
        motionAvailability: PlayMotion = .padHasNone
    ) -> PlayFacts {
        PlayFacts(
            screen: screen,
            target: target,
            destination: destination,
            emulateAs: emulateAs,
            rumble: rumble,
            motion: motion,
            motionAvailability: motionAvailability
        )
    }

    static let stopped = SessionFact(pcName: "Living Room PC", pads: 3, latencyMs: 4, phase: .stoppedResponding)
    static let reconnecting = SessionFact(pcName: "Living Room PC", pads: 2, latencyMs: nil, phase: .reconnecting)
}

/// The windows the mapper tests lay out in, as the scene reads them.
enum WindowFixture {
    /// An iPhone on its side, as the play cover turns it.
    static let phoneOnItsSide = WindowFacts(width: .compact, height: .compact, shape: .landscape)
    /// An iPhone Pro Max on its side: regular across, compact down.
    static let proMaxOnItsSide = WindowFacts(width: .regular, height: .compact, shape: .landscape)
    static let iPadOnItsSide = WindowFacts(width: .regular, height: .regular, shape: .landscape)
    static let iPadUpright = WindowFacts(width: .regular, height: .regular, shape: .portrait)
}
