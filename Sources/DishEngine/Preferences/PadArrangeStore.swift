// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Persists `PadArrange` per-skin layouts independently for landscape and
/// upright orientations, the player's chosen on-screen `PadSkin` (D-73),
/// and D-108 superimposed overlay opacity, stick mode, haptics, hybrid preset,
/// quick-pill visibility, and per-app remembered `PlayControlMode`.
@MainActor
@Observable
package final class PadArrangeStore {
    private static let layoutsKey = "pad_arrange_layouts_v1"
    private static let skinKey = "pad_skin_override_v1"
    private static let opacityKey = "pad_overlay_opacity_v1"
    private static let stickBehaviorKey = "pad_stick_behavior_v1"
    private static let hapticsKey = "pad_haptics_enabled_v1"
    private static let hybridPresetKey = "pad_hybrid_preset_v1"
    private static let quickPillKey = "pad_quick_pill_visibility_v1"
    private static let appModesKey = "pad_control_mode_by_app_v1"

    package private(set) var layouts: [String: PadSkinArrangement]
    package private(set) var skinOverride: PadSkin?
    package private(set) var overlayOpacity: Double
    package private(set) var stickBehavior: PadStickBehavior
    package private(set) var hapticsEnabled: Bool
    package private(set) var hybridPreset: HybridPreset
    package private(set) var quickPillVisibility: QuickPillVisibility
    package private(set) var controlModeByApp: [String: PlayControlMode]
    @ObservationIgnored private let defaults: UserDefaults?

    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.layoutsKey),
           let decoded = try? JSONDecoder().decode([String: PadSkinArrangement].self, from: data)
        {
            layouts = Self.migrateLegacyKeys(decoded)
        } else {
            layouts = [:]
        }
        skinOverride = defaults?.string(forKey: Self.skinKey).flatMap(PadSkin.init(rawValue:))
        if let stored = defaults?.object(forKey: Self.opacityKey) as? Double {
            overlayOpacity = OverlayOpacityBounds.clamp(stored)
        } else {
            overlayOpacity = OverlayOpacityBounds.defaultOpacity
        }
        stickBehavior = defaults?.string(forKey: Self.stickBehaviorKey)
            .flatMap(PadStickBehavior.init(rawValue:)) ?? .floatingTethered
        hapticsEnabled = (defaults?.object(forKey: Self.hapticsKey) as? Bool) ?? true
        hybridPreset = defaults?.string(forKey: Self.hybridPresetKey)
            .flatMap(HybridPreset.init(rawValue:)) ?? .leftStickAndMouse
        quickPillVisibility = defaults?.string(forKey: Self.quickPillKey)
            .flatMap(QuickPillVisibility.init(rawValue:)) ?? .autoFade
        if let data = defaults?.data(forKey: Self.appModesKey),
           let decoded = try? JSONDecoder().decode([String: PlayControlMode].self, from: data)
        {
            controlModeByApp = decoded
        } else {
            controlModeByApp = [:]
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

    package func setHybridPreset(_ preset: HybridPreset) {
        guard hybridPreset != preset else { return }
        hybridPreset = preset
        defaults?.set(preset.rawValue, forKey: Self.hybridPresetKey)
    }

    package func setQuickPillVisibility(_ visibility: QuickPillVisibility) {
        guard quickPillVisibility != visibility else { return }
        quickPillVisibility = visibility
        defaults?.set(visibility.rawValue, forKey: Self.quickPillKey)
    }

    package func rememberedControlMode(forAppKey appKey: String) -> PlayControlMode? {
        controlModeByApp[appKey]
    }

    package func setRememberedControlMode(_ mode: PlayControlMode, forAppKey appKey: String) {
        guard !appKey.isEmpty, controlModeByApp[appKey] != mode else { return }
        controlModeByApp[appKey] = mode
        if let data = try? JSONEncoder().encode(controlModeByApp) {
            defaults?.set(data, forKey: Self.appModesKey)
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
        if let data = try? JSONEncoder().encode(layouts) {
            defaults?.set(data, forKey: Self.layoutsKey)
        }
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
