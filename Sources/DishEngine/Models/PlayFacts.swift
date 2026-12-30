// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// The play surfaces: picture alone (no touch controls), or the three
/// on-screen touch layers (each usable alone or layered over a live PC picture).
package enum PlayScreen: CaseIterable, Hashable, Sendable {
    case picture
    case gamepad
    case touchpad
    case mouse
}

/// Whether the pause menu's Motion can be on, and why not.
package enum PlayMotion: Equatable {
    case available
    /// The emulated pad carries no motion (an Xbox pad).
    case padHasNone
    /// This iPhone has no motion sensors.
    case phoneHasNone
}

/// The slot the phone's touches serve: the on-screen controller, or a pad
/// the phone lends its touchpad or mouse to.
package enum PlayTarget: Equatable {
    case onScreen
    case pad(id: String, name: String)
}

/// The screens the phone can lend a pad: none for a pad with a touchpad of
/// its own or a session that is down; the touchpad when the type renders
/// one; the mouse when the host grants it.
package func lentScreens(padHasTouchpad: Bool, sessionUp: Bool, typeOffersDs4: Bool, hostMouseControl: Bool) -> [PlayScreen] {
    let phoneSourced = !padHasTouchpad && sessionUp
    let offered: [(screen: PlayScreen, open: Bool)] = [(.touchpad, typeOffersDs4), (.mouse, hostMouseControl)]
    return phoneSourced ? offered.filter(\.open).map(\.screen) : []
}

/// The screens the on-screen controller opens besides its gamepad: the
/// mouse when the host grants it on a session that is up. Its touchpad is
/// on the gamepad itself, as a DualShock's or a DualSense's is.
package func onScreenSurfaces(sessionUp: Bool, hostMouseControl: Bool) -> [PlayScreen] {
    sessionUp && hostMouseControl ? [.mouse] : []
}

/// The play screen on display, the slot or Protocol 5 PC it serves, its PC,
/// UIPI pointer refusal, link-loss guard, skin, and PadArrange state.
package struct PlayFacts: Equatable {
    package let screen: PlayScreen
    package let target: PlayTarget
    /// The PC the served slot (or Protocol 5 pointer session) sends to; nil while unbound.
    package let destination: DestinationFact?
    package let emulateAs: EmulatedPad
    package let rumble: Bool
    package let motion: Bool
    package let motionAvailability: PlayMotion
    /// True while Satellite Protocol 5 reports Windows UIPI pointer refusal (`0x0017`).
    package let pointerRefused: Bool
    /// True after the 5 s disconnect grace elapses while a play surface is active.
    package let linkLost: Bool
    /// Connection id for the Reconnect button on the link-loss guard overlay.
    package let targetConnectionId: String?
    /// Active on-screen controller skin (one of the 5 canonical skins, D-73).
    package let skin: PadSkin
    /// Per-orientation PadArrange layout for `skin` (D-73).
    package let landscapeArrangement: PadSkinArrangement
    package let uprightArrangement: PadSkinArrangement

    package init(
        screen: PlayScreen,
        target: PlayTarget = .onScreen,
        destination: DestinationFact? = nil,
        emulateAs: EmulatedPad,
        rumble: Bool,
        motion: Bool,
        motionAvailability: PlayMotion,
        pointerRefused: Bool = false,
        linkLost: Bool = false,
        targetConnectionId: String? = nil,
        skin: PadSkin? = nil,
        landscapeArrangement: PadSkinArrangement = .default,
        uprightArrangement: PadSkinArrangement = .default
    ) {
        self.screen = screen
        self.target = target
        self.destination = destination
        self.emulateAs = emulateAs
        self.rumble = rumble
        self.motion = motion
        self.motionAvailability = motionAvailability
        self.pointerRefused = pointerRefused
        self.linkLost = linkLost
        self.targetConnectionId = targetConnectionId ?? destination?.id
        self.skin = skin ?? PadSkin(emulatedPad: emulateAs)
        self.landscapeArrangement = landscapeArrangement
        self.uprightArrangement = uprightArrangement
    }
}

/// Persisted on-screen gamepad appearance and layout state exposed directly on
/// the On-screen controller's hardware detail page (`ControllerPage`, D-88).
package struct OnScreenPadPreferencesFact: Equatable {
    package let skin: PadSkin
    package let landscapeArrangement: PadSkinArrangement
    package let uprightArrangement: PadSkinArrangement

    package init(
        skin: PadSkin = .xbox,
        landscapeArrangement: PadSkinArrangement = PadSkinArrangement(),
        uprightArrangement: PadSkinArrangement = PadSkinArrangement()
    ) {
        self.skin = skin
        self.landscapeArrangement = landscapeArrangement
        self.uprightArrangement = uprightArrangement
    }
}

/// Decision returned by unified `PlaySessionStore.requestPlay(appId:on:)` (`MS-IOS-05`).
package enum PlayRequestOutcome: Equatable, Sendable {
    case started
    case returnedToStream
    case openJoinChoice(pcId: String, appId: String?)
}
