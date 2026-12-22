// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// How a controller reaches this iPhone.
package enum ControllerLink: Equatable {
    case usbC
    case bluetooth
    case onScreen
}

/// How well the PC a controller is bound to is answering.
package enum LinkHealth: Equatable {
    case online
    /// Being reached for right now.
    case connecting
    case lost
}

/// The PC a controller sends to, and how it is answering.
package struct DestinationFact: Equatable {
    /// The PC's connection id, which Reconnect reaches for; empty in a
    /// preview that names none.
    package let id: String
    package let name: String
    package let health: LinkHealth
    /// Whether the PC is applying the controller's settings right now.
    package let updating: Bool

    package init(id: String = "", name: String, health: LinkHealth, updating: Bool = false) {
        self.id = id
        self.name = name
        self.health = health
        self.updating = updating
    }
}

/// One switch a controller carries, and whether it is on.
package struct ControllerFeatureFact: Equatable {
    package let feature: SlotSwitch
    package let enabled: Bool

    package init(feature: SlotSwitch, enabled: Bool) {
        self.feature = feature
        self.enabled = enabled
    }
}

/// What the Motion row needs of the PC: whether the pad's PC carries motion
/// now (its session is up), and the satellite's word from the last apply,
/// nil until it has given one.
package struct MotionFact: Equatable {
    package let carries: Bool
    package let status: MotionBackendStatus?

    package init(carries: Bool, status: MotionBackendStatus?) {
        self.carries = carries
        self.status = status
    }
}

/// What a pad on a Moonlight host is emulated as, in the protocol's own
/// numbering (0 Auto, 1 Xbox, 2 PlayStation, 3 Nintendo): the type its
/// binding holds, and whether the person picked it over the host's own.
package struct HostEmulationFact: Equatable {
    package let type: Int
    package let isOverride: Bool

    package init(type: Int, isOverride: Bool) {
        self.type = type
        self.isOverride = isOverride
    }
}

/// A Steam Controller's trackpad pick: the picks its model offers, in the
/// picker's order, and the one in force.
package struct TrackpadsFact: Equatable {
    package let choices: [TouchpadPick]
    package let pick: TouchpadPick

    package init(choices: [TouchpadPick], pick: TouchpadPick) {
        self.choices = choices
        self.pick = pick
    }
}

/// The controller database's record for a pad Dish reads itself: its id,
/// its verification, and the issues it shows on this device over its
/// transport. Its words are the database's strings, which the app reads.
package struct ControllerRecordFact: Equatable {
    package let id: String
    package let verification: ControllerVerification
    package let issues: [ControllerIssue]

    package init(id: String, verification: ControllerVerification, issues: [ControllerIssue] = []) {
        self.id = id
        self.verification = verification
        self.issues = issues
    }
}

/// A controller Dish knows: a pad on a link, or the on-screen gamepad.
package struct ControllerFact: Equatable, Identifiable {
    package let id: String
    package let name: String
    package let link: ControllerLink
    /// Nil when the pad does not report a level (the on-screen gamepad).
    package let batteryPercent: Int?
    /// True while a physical controller reports its battery is charging.
    package let batteryCharging: Bool
    /// False for a remembered physical controller that is currently powered off or disconnected.
    package let connected: Bool
    /// Nil while the controller is bound to no PC.
    package let destination: DestinationFact?
    package let family: PadFamily
    /// The pad the PC is to see: the user's pick, else the family's own.
    package let emulateAs: EmulatedPad
    /// The switches the pad has the hardware for, in the page's order.
    package let features: [ControllerFeatureFact]
    /// False for a pad iOS lists without the extended profile, which Dish
    /// cannot read.
    package let supported: Bool
    /// The PC's side of the Motion row.
    package let motion: MotionFact
    /// Nil unless the controller is bound to a Moonlight host.
    package let hostEmulation: HostEmulationFact?
    /// The screens the phone can lend the pad: its touchpad or its mouse
    /// sent through the pad's slot. Empty for a pad with a touchpad of its
    /// own, and for the on-screen controller, whose screens are its own.
    package let surfaces: [PlayScreen]
    /// A Steam Controller's trackpads, in place of the Touchpad switch; nil
    /// for every other controller.
    package let trackpads: TrackpadsFact?
    /// How Dish reads the pad; nil for the on-screen controller.
    package let source: PadSource?
    /// The database's record, found only for a pad whose ids Dish reads
    /// itself: GameController names none.
    package let record: ControllerRecordFact?

    package init(
        id: String,
        name: String,
        link: ControllerLink,
        batteryPercent: Int?,
        batteryCharging: Bool = false,
        connected: Bool = true,
        destination: DestinationFact?,
        family: PadFamily = .other,
        emulateAs: EmulatedPad = .xboxWireless,
        features: [ControllerFeatureFact] = [],
        supported: Bool = true,
        motion: MotionFact = MotionFact(carries: false, status: nil),
        hostEmulation: HostEmulationFact? = nil,
        surfaces: [PlayScreen] = [],
        trackpads: TrackpadsFact? = nil,
        source: PadSource? = nil,
        record: ControllerRecordFact? = nil
    ) {
        self.id = id
        self.name = name
        self.link = link
        self.batteryPercent = batteryPercent
        self.batteryCharging = batteryCharging
        self.connected = connected
        self.destination = destination
        self.family = family
        self.emulateAs = emulateAs
        self.features = features
        self.supported = supported
        self.motion = motion
        self.hostEmulation = hostEmulation
        self.surfaces = surfaces
        self.trackpads = trackpads
        self.source = source
        self.record = record
    }
}

/// How an attached pad reaches the iPhone.
package enum PadLink: Hashable {
    case usbC
    case bluetooth
}

/// A pad attached to this iPhone, as setup offers it: its family picks the
/// default emulation, and its link and battery word its row.
package struct AttachedPadFact: Equatable, Identifiable {
    package let id: String
    package let name: String
    package let family: EmulatedPad
    package let link: PadLink
    package let batteryPercent: Int?

    package init(id: String, name: String, family: EmulatedPad, link: PadLink, batteryPercent: Int?) {
        self.id = id
        self.name = name
        self.family = family
        self.link = link
        self.batteryPercent = batteryPercent
    }
}
