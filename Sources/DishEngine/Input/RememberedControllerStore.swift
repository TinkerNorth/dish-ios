// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// A physical controller the user bound or configured, kept so it stays visible
/// in Controllers (offline) and Bindings (waiting for controller) when powered
/// off, and can be forgotten from its Controller page.
package struct RememberedController: Codable, Equatable, Identifiable {
    package var id: String
    package var name: String
    package var link: String
    package var family: String
    package var hasMotion: Bool
    package var hasTouchpad: Bool
    package var hasRumble: Bool
    package var hasTriggerEffects: Bool
    package var hasLightbar: Bool
    package var hasPlayerLeds: Bool
    package var hasBattery: Bool
    package var trackpads: String

    package var padLink: ControllerLink {
        link == "usbC" ? .usbC : .bluetooth
    }

    package var padFamily: PadFamily {
        switch family {
        case "dualSense": .dualSense
        case "dualShock4": .dualShock4
        case "xbox": .xbox
        case "nintendo": .nintendo
        default: .other
        }
    }

    package var capabilities: ControllerCapabilities {
        ControllerCapabilities(
            hasMotion: hasMotion,
            hasTouchpad: hasTouchpad,
            hasRumble: hasRumble,
            hasLightbar: hasLightbar,
            hasBattery: hasBattery,
            hasTriggerEffects: hasTriggerEffects,
            hasPlayerLeds: hasPlayerLeds
        )
    }

    package var steamTrackpads: SteamTrackpads {
        switch trackpads {
        case "twoPads": .twoPads
        case "rightStickByDefault": .rightStickByDefault
        default: .none
        }
    }

    package init(slot: ControllerSlot) {
        id = slot.id
        name = slot.name
        link = slot.link == .usbC ? "usbC" : "bluetooth"
        family = Self.encodeFamily(slot.family)
        hasMotion = slot.capabilities.hasMotion
        hasTouchpad = slot.capabilities.hasTouchpad
        hasRumble = slot.capabilities.hasRumble
        hasTriggerEffects = slot.capabilities.hasTriggerEffects
        hasLightbar = slot.capabilities.hasLightbar
        hasPlayerLeds = slot.capabilities.hasPlayerLeds
        hasBattery = slot.capabilities.hasBattery
        trackpads = Self.encodeTrackpads(slot.trackpads)
    }

    private static func encodeFamily(_ family: PadFamily) -> String {
        switch family {
        case .dualSense: "dualSense"
        case .dualShock4: "dualShock4"
        case .xbox: "xbox"
        case .nintendo: "nintendo"
        case .other: "other"
        }
    }

    private static func encodeTrackpads(_ trackpads: SteamTrackpads) -> String {
        switch trackpads {
        case .twoPads: "twoPads"
        case .rightStickByDefault: "rightStickByDefault"
        case .none: "none"
        }
    }
}

/// Persists remembered physical controllers under `remembered_controllers_v1`.
@MainActor
@Observable
package final class RememberedControllerStore {
    private static let key = "remembered_controllers_v1"

    package private(set) var controllers: [RememberedController]
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let corruptOnDisk: Bool

    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        guard let defaults else {
            corruptOnDisk = false
            controllers = []
            return
        }
        switch PersistedJsonStore.loadData([RememberedController].self, from: defaults, forKey: Self.key) {
        case let .loaded(decoded):
            corruptOnDisk = false
            controllers = decoded
        case .missing:
            corruptOnDisk = false
            controllers = []
        case .corrupt:
            corruptOnDisk = true
            controllers = []
        }
    }

    package func remember(_ slot: ControllerSlot) {
        guard slot.readable else { return }
        let record = RememberedController(slot: slot)
        if let index = controllers.firstIndex(where: { $0.id == slot.id }) {
            guard controllers[index] != record else { return }
            controllers[index] = record
        } else {
            controllers.append(record)
        }
        persist()
    }

    package func forget(slotId: String) {
        let before = controllers.count
        controllers.removeAll { $0.id == slotId }
        guard controllers.count != before else { return }
        persist()
    }

    private func persist() {
        guard !corruptOnDisk, let defaults, let data = try? JSONEncoder().encode(controllers) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
