// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Persists `PadArrange` per-skin layouts independently for landscape and
/// upright orientations, the player's chosen on-screen `PadSkin` (D-73),
/// and D-108 superimposed overlay opacity, stick mode, haptics, hybrid preset,
/// and per-app remembered `PlayControlMode`.
@MainActor
@Observable
package final class PadArrangeStore {
    private static let layoutsKey = "pad_arrange_layouts_v1"
    private static let skinKey = "pad_skin_override_v1"
    private static let opacityKey = "pad_overlay_opacity_v1"
    private static let stickBehaviorKey = "pad_stick_behavior_v1"
    private static let hapticsKey = "pad_haptics_enabled_v1"
    private static let appModesKey = "pad_control_mode_by_app_v1"

    package private(set) var layouts: [String: PadSkinArrangement]
    package private(set) var skinOverride: PadSkin?
    package private(set) var overlayOpacity: Double
    package private(set) var stickBehavior: PadStickBehavior
    package private(set) var hapticsEnabled: Bool
    package private(set) var controlModeByApp: [String: PlayControlMode]
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var layoutsCorrupt = false
    @ObservationIgnored private var appModesCorrupt = false

    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        let loadedLayouts = Self.loadLayouts(from: defaults)
        layouts = loadedLayouts.values
        layoutsCorrupt = loadedLayouts.corrupt
        skinOverride = defaults?.string(forKey: Self.skinKey).flatMap(PadSkin.init(rawValue:))
        overlayOpacity = (defaults?.object(forKey: Self.opacityKey) as? Double).map(OverlayOpacityBounds.clamp)
            ?? OverlayOpacityBounds.defaultOpacity
        stickBehavior = defaults?.string(forKey: Self.stickBehaviorKey)
            .flatMap(PadStickBehavior.init(rawValue:)) ?? .floatingTethered
        hapticsEnabled = (defaults?.object(forKey: Self.hapticsKey) as? Bool) ?? true
        let loadedModes = Self.loadAppModes(from: defaults)
        controlModeByApp = loadedModes.values
        appModesCorrupt = loadedModes.corrupt
    }

    private static func loadLayouts(from defaults: UserDefaults?) -> (values: [String: PadSkinArrangement], corrupt: Bool) {
        guard let defaults else { return ([:], false) }
        switch PersistedJsonStore.loadData([String: PadSkinArrangement].self, from: defaults, forKey: layoutsKey) {
        case let .loaded(decoded): return (migrateLegacyKeys(decoded), false)
        case .missing: return ([:], false)
        case .corrupt: return ([:], true)
        }
    }

    private static func loadAppModes(from defaults: UserDefaults?) -> (values: [String: PlayControlMode], corrupt: Bool) {
        guard let defaults else { return ([:], false) }
        switch PersistedJsonStore.loadData([String: PlayControlMode].self, from: defaults, forKey: appModesKey) {
        case let .loaded(decoded): return (decoded, false)
        case .missing: return ([:], false)
        case .corrupt: return ([:], true)
        }
    }

    package func setOverlayOpacity(_ value: Double) {
        let clamped = OverlayOpacityBounds.clamp(value)
        guard abs(clamped - overlayOpacity) > 0.001 else { return }
        overlayOpacity = clamped
        defaults?.set(clamped, forKey: Self.opacityKey)
    }

    package func setStickBehavior(_ behavior: PadStickBehavior) {
        guard stickBehavior != behavior else { return }
        stickBehavior = behavior
        defaults?.set(behavior.rawValue, forKey: Self.stickBehaviorKey)
    }

    package func setHapticsEnabled(_ enabled: Bool) {
        guard hapticsEnabled != enabled else { return }
        hapticsEnabled = enabled
        defaults?.set(enabled, forKey: Self.hapticsKey)
    }

    package func rememberedControlMode(forAppKey appKey: String) -> PlayControlMode? {
        controlModeByApp[appKey]
    }

    package func setRememberedControlMode(_ mode: PlayControlMode, forAppKey appKey: String) {
        guard !appKey.isEmpty, controlModeByApp[appKey] != mode else { return }
        controlModeByApp[appKey] = mode
        persistAppModes()
    }

    package func forgetPc(_ pcId: String) {
        let prefix = "\(pcId)::"
        let before = controlModeByApp.count
        controlModeByApp = controlModeByApp.filter { !$0.key.hasPrefix(prefix) }
        guard controlModeByApp.count != before else { return }
        persistAppModes()
    }

    package func migratePcId(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        let oldPrefix = "\(oldId)::"
        let matching = controlModeByApp.filter { $0.key.hasPrefix(oldPrefix) }
        guard !matching.isEmpty else { return }
        for (key, mode) in matching {
            let suffix = String(key.dropFirst(oldPrefix.count))
            let newKey = "\(newId)::\(suffix)"
            controlModeByApp.removeValue(forKey: key)
            if controlModeByApp[newKey] == nil {
                controlModeByApp[newKey] = mode
            }
        }
        persistAppModes()
    }

    private func persistAppModes() {
        guard !appModesCorrupt, let defaults else { return }
        if controlModeByApp.isEmpty {
            defaults.removeObject(forKey: Self.appModesKey)
        } else if let data = try? JSONEncoder().encode(controlModeByApp) {
            defaults.set(data, forKey: Self.appModesKey)
        }
    }

    package func arrangement(skin: PadSkin, orientation: PadArrangeOrientation) -> PadSkinArrangement {
        layouts[Self.slotKey(skin: skin, orientation: orientation)] ?? .default
    }

    package func update(
        skin: PadSkin,
        orientation: PadArrangeOrientation,
        cluster: PadCluster,
        _ transform: (inout PadClusterLayout) -> Void
    ) {
        let key = Self.slotKey(skin: skin, orientation: orientation)
        let current = layouts[key] ?? .default
        let updated = current.updating(cluster, transform)
        guard updated != current else { return }
        layouts[key] = updated
        persistLayouts()
    }

    package func reset(skin: PadSkin, orientation: PadArrangeOrientation) {
        let key = Self.slotKey(skin: skin, orientation: orientation)
        guard layouts.removeValue(forKey: key) != nil else { return }
        persistLayouts()
    }

    package func setSkin(_ skin: PadSkin?) {
        skinOverride = skin
        if let skin {
            defaults?.set(skin.rawValue, forKey: Self.skinKey)
        } else {
            defaults?.removeObject(forKey: Self.skinKey)
        }
    }

    private func persistLayouts() {
        guard !layoutsCorrupt, let data = try? JSONEncoder().encode(layouts) else { return }
        defaults?.set(data, forKey: Self.layoutsKey)
    }

    private static func slotKey(skin: PadSkin, orientation: PadArrangeOrientation) -> String {
        "\(skin.rawValue):\(orientation.rawValue)"
    }

    /// Migrates pre-orientation flat skin keys (e.g. `"xbox"`) into explicit
    /// `":landscape"` slots without overwriting newer orientation-keyed entries.
    private static func migrateLegacyKeys(_ decoded: [String: PadSkinArrangement]) -> [String: PadSkinArrangement] {
        var result: [String: PadSkinArrangement] = [:]
        for (key, value) in decoded where key.contains(":") {
            result[key] = value
        }
        for (key, value) in decoded where !key.contains(":") {
            let landscapeKey = "\(key):\(PadArrangeOrientation.landscape.rawValue)"
            if result[landscapeKey] == nil {
                result[landscapeKey] = value
            }
        }
        return result
    }
}
