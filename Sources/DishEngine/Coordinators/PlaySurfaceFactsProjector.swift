// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Where the play surface stands: the screen that is up, the pad or the PC
/// the phone is aimed at, and whether that PC's link was lost.
@MainActor
struct PlaySurfaceState {
    let screen = StateSource<PlayScreen?>(initial: nil)
    let target = StateSource<String>(initial: onScreenSlotId)
    let pointerConnectionId = StateSource<String?>(initial: nil)
    let linkLost: StateSource<Bool>
}

/// Projects the play surface's facts: what the play screen shows of its
/// target and destination, and the on-screen controller as the controller
/// rows read it.
@MainActor
final class PlaySurfaceFactsProjector {
    var readDestination: (@MainActor (String) -> DestinationFact?)?
    var readMotionFact: (@MainActor (String) -> MotionFact)?

    private let pads: ControllerStack
    private let network: NetworkStack
    private let padArrange: PadArrangeStore
    private let onScreen: OnScreenPad
    private let state: PlaySurfaceState

    init(pads: ControllerStack, network: NetworkStack, padArrange: PadArrangeStore, onScreen: OnScreenPad, state: PlaySurfaceState) {
        self.pads = pads
        self.network = network
        self.padArrange = padArrange
        self.onScreen = onScreen
        self.state = state
    }

    var playFacts: PlayFacts? {
        guard let currentScreen = state.screen.state else { return nil }
        let switches = pads.switches.preferences(for: onScreenSlotId)
        let skin = activePadSkin
        let connId = activePlayConnectionId
        let refused = connId.flatMap { network.wifi.get($0)?.pointerRefused } ?? false
        return PlayFacts(
            screen: currentScreen,
            target: playTargetFact,
            destination: activePlayDestination,
            emulateAs: onScreenEmulateAs,
            rumble: switches.rumble,
            motion: switches.motion,
            motionAvailability: playMotion,
            pointerRefused: currentScreen == .mouse && refused,
            linkLost: state.linkLost.state,
            targetConnectionId: connId,
            skin: skin,
            landscapeArrangement: padArrange.arrangement(skin: skin, orientation: .landscape),
            uprightArrangement: padArrange.arrangement(skin: skin, orientation: .upright)
        )
    }

    var onScreenPadPreferences: OnScreenPadPreferencesFact {
        let skin = activePadSkin
        return OnScreenPadPreferencesFact(
            skin: skin,
            landscapeArrangement: padArrange.arrangement(skin: skin, orientation: .landscape),
            uprightArrangement: padArrange.arrangement(skin: skin, orientation: .upright)
        )
    }

    var onScreenFact: [ControllerFact] {
        let switches = pads.switches.preferences(for: onScreenSlotId)
        let carried: [SlotSwitch] = onScreen.hasMotionSensor ? [.motion, .rumble] : [.rumble]
        return [ControllerFact(
            id: onScreenSlotId,
            name: pads.names.name(for: onScreenSlotId) ?? "",
            link: .onScreen,
            batteryPercent: nil,
            destination: readDestination?(onScreenSlotId),
            emulateAs: onScreenEmulateAs,
            features: carried.map { ControllerFeatureFact(feature: $0, enabled: switches.isOn($0)) },
            motion: readMotionFact?(onScreenSlotId) ?? MotionFact(carries: false, status: nil),
            hostEmulation: network.hub.hostEmulation(slotId: onScreenSlotId),
            surfaces: onScreenPhoneSurfaces
        )]
    }

    var onScreenCapabilities: ControllerCapabilities {
        ControllerCapabilities(hasMotion: onScreen.hasMotionSensor, hasTouchpad: true, hasRumble: true, hasBattery: true)
    }

    func phoneSurfaces(slotId: String, capabilities: ControllerCapabilities) -> [PlayScreen] {
        guard let connectionId = network.hub.bindings[slotId],
              let conn = network.wifi.get(connectionId) else { return [] }
        return lentScreens(
            padHasTouchpad: capabilities.hasTouchpad,
            sessionUp: sessionIsUp(network.hub.summary(connectionId)?.live),
            typeOffersDs4: conn.typeOffersDs4(for: slotId),
            hostMouseControl: conn.hostMouseControl
        )
    }

    func phoneSurface(on slotId: String) -> PhoneSurface? {
        guard state.pointerConnectionId.state == nil, slotId == state.target.state else { return nil }
        switch state.screen.state {
        case .touchpad: return .touchpad
        case .mouse: return .mouse
        case .gamepad, .picture, nil: return nil
        }
    }

    /// The PC play is aimed at: the one the pointer goes to, else the one the
    /// aimed pad is bound to.
    var activePlayConnectionId: String? {
        state.pointerConnectionId.state ?? network.hub.bindings[state.target.state]
    }

    var onScreenEmulateAs: EmulatedPad {
        pads.types.typeFor(onScreenSlotId) ?? InputKind.onScreen.defaultEmulation
    }

    var playMotion: PlayMotion {
        guard onScreenEmulateAs.hasMotion else { return .padHasNone }
        guard onScreen.hasMotionSensor else { return .phoneHasNone }
        return .available
    }

    private var onScreenPhoneSurfaces: [PlayScreen] {
        guard let connectionId = network.hub.bindings[onScreenSlotId],
              let conn = network.wifi.get(connectionId) else { return [] }
        return onScreenSurfaces(
            sessionUp: sessionIsUp(network.hub.summary(connectionId)?.live),
            hostMouseControl: conn.hostMouseControl
        )
    }

    private var activePadSkin: PadSkin {
        padArrange.skinOverride ?? PadSkin(emulatedPad: onScreenEmulateAs)
    }

    private var activePlayDestination: DestinationFact? {
        if let connId = state.pointerConnectionId.state, let row = network.hub.summary(connId) {
            return DestinationFact(id: row.id, name: row.recordName, health: linkHealth(row.live))
        }
        return readDestination?(state.target.state)
    }

    private var playTargetFact: PlayTarget {
        let target = state.target.state
        guard target != onScreenSlotId else { return .onScreen }
        let name = pads.names.name(for: target)
            ?? pads.slots.first { $0.id == target }?.name
            ?? target
        return .pad(id: target, name: name)
    }
}
