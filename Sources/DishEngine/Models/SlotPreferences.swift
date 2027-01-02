// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernel
import Foundation

/// The switches a controller carries on its own, beneath the global ones:
/// motion, rumble, the touchpad, and on iOS the light bar, the adaptive
/// triggers and the player LEDs, which the controller page lists beside
/// them. An unwritten switch is on. iOS gives apps no pad microphone or
/// speaker, so dish-mac's two audio switches have no field here.
package struct SlotPreferences: Hashable {
    package var motion = true
    package var rumble = true
    package var touchpad = true
    package var lightbar = true
    package var triggerEffects = true
    package var playerLeds = true

    package init(
        motion: Bool = true,
        rumble: Bool = true,
        touchpad: Bool = true,
        lightbar: Bool = true,
        triggerEffects: Bool = true,
        playerLeds: Bool = true
    ) {
        self.motion = motion
        self.rumble = rumble
        self.touchpad = touchpad
        self.lightbar = lightbar
        self.triggerEffects = triggerEffects
        self.playerLeds = playerLeds
    }

    package func isOn(_ toggle: SlotSwitch) -> Bool {
        switch toggle {
        case .motion: motion
        case .rumble: rumble
        case .touchpad: touchpad
        case .lightbar: lightbar
        case .triggerEffects: triggerEffects
        case .playerLeds: playerLeds
        }
    }

    package func with(_ toggle: SlotSwitch, _ enabled: Bool) -> SlotPreferences {
        var next = self
        switch toggle {
        case .motion: next.motion = enabled
        case .rumble: next.rumble = enabled
        case .touchpad: next.touchpad = enabled
        case .lightbar: next.lightbar = enabled
        case .triggerEffects: next.triggerEffects = enabled
        case .playerLeds: next.playerLeds = enabled
        }
        return next
    }
}

/// The switches a controller carries, in the order the controller page
/// lists them, for the intent that flips one.
package enum SlotSwitch: CaseIterable, Hashable {
    case motion
    case rumble
    case triggerEffects
    case lightbar
    case playerLeds
    case touchpad

    /// Whether the pad has the hardware the switch is for.
    package func isCarried(by capabilities: ControllerCapabilities) -> Bool {
        switch self {
        case .motion: capabilities.hasMotion
        case .rumble: capabilities.hasRumble
        case .triggerEffects: capabilities.hasTriggerEffects
        case .lightbar: capabilities.hasLightbar
        case .playerLeds: capabilities.hasPlayerLeds
        case .touchpad: capabilities.hasTouchpad
        }
    }
}

/// The switches that reach the wire, the hot path and the return paths for
/// one controller: the global switch and the controller's own, both on, and
/// the screen the phone lends it.
package func effectiveFlags(
    global: ForwardingFlags,
    slot: SlotPreferences,
    phoneSurface: PhoneSurface? = nil
) -> ForwardingFlags {
    ForwardingFlags(
        motion: global.motion && slot.motion,
        touchpad: global.touchpad && slot.touchpad,
        rumble: global.rumble && slot.rumble,
        lightbar: global.lightbar && slot.lightbar,
        triggerEffects: slot.triggerEffects,
        playerLeds: slot.playerLeds,
        phoneSurface: phoneSurface
    )
}

/// The per-controller switches, keyed by the slot's stable id, kept in
/// `UserDefaults` as the fleet keeps them: one JSON array per feature, each
/// row `{"slotId": …, "enabled": …}`, under dish-mac's `motion_preferences`,
/// `rumble_preferences` and `touchpad_preferences`, and under
/// `lightbar_preferences`, `trigger_effects_preferences` and
/// `player_leds_preferences` for the three iOS lists beside them. A garbled
/// blob reads as an empty list: losing the switches beats bricking startup.
@MainActor
package final class SlotPreferenceStore {
    static let motionKey = "motion_preferences"
    static let rumbleKey = "rumble_preferences"
    static let touchpadKey = "touchpad_preferences"
    static let lightbarKey = "lightbar_preferences"
    static let triggerEffectsKey = "trigger_effects_preferences"
    static let playerLedsKey = "player_leds_preferences"

    private static let keys: [(SlotSwitch, String)] = [
        (.motion, motionKey),
        (.rumble, rumbleKey),
        (.touchpad, touchpadKey),
        (.lightbar, lightbarKey),
        (.triggerEffects, triggerEffectsKey),
        (.playerLeds, playerLedsKey)
    ]

    private let defaults: UserDefaults
    private let source: StateSource<[String: SlotPreferences]>
    private let corruptKeys: Set<String>

    package var state: [String: SlotPreferences] {
        source.state
    }

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        let loaded = Self.read(defaults)
        corruptKeys = loaded.corruptKeys
        source = StateSource(initial: loaded.values)
    }

    /// A controller never switched reads as all on.
    package func preferences(for slotId: String) -> SlotPreferences {
        state[slotId] ?? SlotPreferences()
    }

    /// Persists and republishes; the same switch twice is one change.
    package func set(_ toggle: SlotSwitch, _ enabled: Bool, for slotId: String) {
        let current = preferences(for: slotId)
        guard current.isOn(toggle) != enabled else { return }
        var all = state
        all[slotId] = current.with(toggle, enabled)
        source.setState(all)
        write(all)
    }

    /// Removes stored switches for `slotId` when the controller is forgotten.
    package func forget(slotId: String) {
        guard state[slotId] != nil else { return }
        var all = state
        all.removeValue(forKey: slotId)
        source.setState(all)
        write(all)
    }

    private func write(_ all: [String: SlotPreferences]) {
        for (toggle, key) in Self.keys where !corruptKeys.contains(key) {
            defaults.set(Self.rows(all, toggle), forKey: key)
        }
    }

    private struct StoredRow: Codable {
        let slotId: String
        let enabled: Bool
    }

    private struct LossyRow: Decodable {
        let value: StoredRow?

        init(from decoder: Decoder) throws {
            value = try? StoredRow(from: decoder)
        }
    }

    /// One row per controller, in a stable order, as the fleet's JSON shape.
    private static func rows(_ all: [String: SlotPreferences], _ toggle: SlotSwitch) -> String {
        let rows = all.keys.sorted().map { slotId in
            StoredRow(slotId: slotId, enabled: (all[slotId] ?? SlotPreferences()).isOn(toggle))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try? encoder.encode(rows)
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    private static func read(_ defaults: UserDefaults) -> (values: [String: SlotPreferences], corruptKeys: Set<String>) {
        var all: [String: SlotPreferences] = [:]
        var corrupt: Set<String> = []
        for (toggle, key) in keys {
            switch PersistedJsonStore.loadString([LossyRow].self, from: defaults, forKey: key) {
            case let .loaded(decoded):
                for (slotId, enabled) in validRows(from: decoded) {
                    all[slotId] = (all[slotId] ?? SlotPreferences()).with(toggle, enabled)
                }
            case .missing:
                break
            case .corrupt:
                corrupt.insert(key)
            }
        }
        return (all, corrupt)
    }

    /// The rows of one feature's list; anything but a list of
    /// `{slotId, enabled}` rows reads as nothing written, and one bad row
    /// never discards valid siblings.
    static func parse(_ json: String?) -> [(String, Bool)] {
        guard let json, let decoded = try? JSONDecoder().decode([LossyRow].self, from: Data(json.utf8)) else { return [] }
        return validRows(from: decoded)
    }

    private static func validRows(from decoded: [LossyRow]) -> [(String, Bool)] {
        decoded.compactMap { entry -> (String, Bool)? in
            guard let row = entry.value, !row.slotId.isEmpty else { return nil }
            return (row.slotId, row.enabled)
        }
    }
}
