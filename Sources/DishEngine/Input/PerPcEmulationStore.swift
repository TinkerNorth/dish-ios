// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Remembers the last `EmulatedPad` picked for each `(slotId, connectionId)`
/// pair (D-5) so `BindingEditor` preselects and tags `"Last used on <PC>"`.
@MainActor
@Observable
package final class PerPcEmulationStore {
    private static let key = "per_pc_emulated_pad"

    package private(set) var entries: [String: String]
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let corruptOnDisk: Bool

    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        guard let defaults else {
            corruptOnDisk = false
            entries = [:]
            return
        }
        switch PersistedJsonStore.loadDictionary(from: defaults, forKey: Self.key) {
        case let .loaded(decoded):
            corruptOnDisk = false
            entries = decoded
        case .missing:
            corruptOnDisk = false
            entries = [:]
        case .corrupt:
            corruptOnDisk = true
            entries = [:]
        }
    }

    package func remembered(slotId: String, connectionId: String) -> EmulatedPad? {
        guard let raw = entries[Self.pairKey(slotId: slotId, connectionId: connectionId)] else { return nil }
        return Self.decode(raw)
    }

    package func allRemembered(slotId: String) -> [String: EmulatedPad] {
        let prefix = "\(slotId)|"
        var out: [String: EmulatedPad] = [:]
        for (key, raw) in entries where key.hasPrefix(prefix) {
            guard let pad = Self.decode(raw) else { continue }
            out[String(key.dropFirst(prefix.count))] = pad
        }
        return out
    }

    package func remember(_ pad: EmulatedPad, slotId: String, connectionId: String) {
        entries[Self.pairKey(slotId: slotId, connectionId: connectionId)] = Self.encode(pad)
        persist()
    }

    package func forget(slotId: String, connectionId: String) {
        entries.removeValue(forKey: Self.pairKey(slotId: slotId, connectionId: connectionId))
        persist()
    }

    package func forgetAll(slotId: String) {
        let prefix = "\(slotId)|"
        let before = entries.count
        entries = entries.filter { !$0.key.hasPrefix(prefix) }
        guard entries.count != before else { return }
        persist()
    }

    package func forgetConnection(_ connectionId: String) {
        let suffix = "|\(connectionId)"
        let before = entries.count
        entries = entries.filter { !$0.key.hasSuffix(suffix) }
        guard entries.count != before else { return }
        persist()
    }

    package func migrateConnection(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        let suffix = "|\(oldId)"
        var next = entries
        var changed = false
        for (key, value) in entries where key.hasSuffix(suffix) {
            let slotId = String(key.dropLast(suffix.count))
            let newKey = Self.pairKey(slotId: slotId, connectionId: newId)
            next.removeValue(forKey: key)
            if next[newKey] == nil {
                next[newKey] = value
            }
            changed = true
        }
        guard changed else { return }
        entries = next
        persist()
    }

    private func persist() {
        guard !corruptOnDisk else { return }
        defaults?.set(entries, forKey: Self.key)
    }

    private static func pairKey(slotId: String, connectionId: String) -> String {
        "\(slotId)|\(connectionId)"
    }

    private static func encode(_ pad: EmulatedPad) -> String {
        switch pad {
        case .dualSense: "dualSense"
        case .dualShock4: "dualShock4"
        case .xboxWireless: "xboxWireless"
        case .switchPro: "switchPro"
        case .dualSenseEdge: "dualSenseEdge"
        }
    }

    private static func decode(_ raw: String) -> EmulatedPad? {
        switch raw {
        case "dualSense": .dualSense
        case "dualShock4": .dualShock4
        case "xboxWireless": .xboxWireless
        case "switchPro": .switchPro
        case "dualSenseEdge": .dualSenseEdge
        default: nil
        }
    }
}
