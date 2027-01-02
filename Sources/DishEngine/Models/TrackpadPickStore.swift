// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Each Steam Controller's chosen trackpad pick, keyed by its slot id, under
/// dish-mac's `touchpad_mode_preferences`: one JSON array, each row
/// `{"slotId": …, "mode": …}` in the wire's words. Only a chosen pick is
/// written, so an unchosen pad follows its model's default. A garbled blob
/// or a mode that is no wire word reads as nothing chosen.
@MainActor
package final class TrackpadPickStore {
    static let picksKey = "touchpad_mode_preferences"

    private let defaults: UserDefaults
    private let source: StateSource<[String: TouchpadPick]>
    private var corruptOnDisk = false

    package var state: [String: TouchpadPick] {
        source.state
    }

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        switch PersistedJsonStore.loadString([LossyRow].self, from: defaults, forKey: Self.picksKey) {
        case let .loaded(decoded):
            source = StateSource(initial: Self.pairs(from: decoded))
        case .missing:
            source = StateSource(initial: [:])
        case .corrupt:
            corruptOnDisk = true
            source = StateSource(initial: [:])
        }
    }

    package func pick(for slotId: String) -> TouchpadPick? {
        state[slotId]
    }

    package func setPick(_ pick: TouchpadPick, for slotId: String) {
        guard state[slotId] != pick else { return }
        var next = state
        next[slotId] = pick
        if !corruptOnDisk {
            defaults.set(Self.rows(next), forKey: Self.picksKey)
        }
        source.setState(next)
    }

    package func forget(slotId: String) {
        guard state[slotId] != nil else { return }
        var next = state
        next.removeValue(forKey: slotId)
        if !corruptOnDisk {
            defaults.set(Self.rows(next), forKey: Self.picksKey)
        }
        source.setState(next)
    }

    private struct StoredRow: Codable {
        let slotId: String
        let mode: String
    }

    private struct LossyRow: Decodable {
        let value: StoredRow?

        init(from decoder: Decoder) throws {
            value = try? StoredRow(from: decoder)
        }
    }

    private static func rows(_ picks: [String: TouchpadPick]) -> String {
        let rows = picks.keys.sorted().map { StoredRow(slotId: $0, mode: (picks[$0] ?? .off).wireName) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try? encoder.encode(rows)
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    static func parse(_ json: String?) -> [String: TouchpadPick] {
        guard let json, let decoded = try? JSONDecoder().decode([LossyRow].self, from: Data(json.utf8)) else { return [:] }
        return pairs(from: decoded)
    }

    private static func pairs(from decoded: [LossyRow]) -> [String: TouchpadPick] {
        let pairs = decoded.compactMap { entry -> (String, TouchpadPick)? in
            guard let row = entry.value, !row.slotId.isEmpty, isValidTouchpadPickName(row.mode) else { return nil }
            return (row.slotId, TouchpadPick(wireName: row.mode))
        }
        return Dictionary(pairs) { _, last in last }
    }
}
