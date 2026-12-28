// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Canonical 5-mode superimposed play control selector over live PC video (`D-108`).
package enum PlayControlMode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    /// Clean full-screen video (zero controls on screen; ideal with physical gamepad or KBM).
    case none
    /// Translucent trackpad with ballistic cursor, 2-finger scroll/RMB, pinch zoom & Mouse Action Dock.
    case trackpad
    /// Direct 1:1 touch (or native Windows multi-touch) + Apple Pencil `MSG_PEN` + zoom/pan.
    case directTouch
    /// Translucent superimposed on-screen gamepad (floating thumbsticks + haptics + customizable opacity).
    case gamepad
    /// Simultaneous left stick/gamepad cluster + trackpad/mouse zone over live video.
    case hybrid

    package var showsTouchpadOrMouse: Bool {
        self == .trackpad || self == .directTouch || self == .hybrid
    }

    package var showsGamepad: Bool {
        self == .gamepad || self == .hybrid
    }
}

/// Thumbstick anchor mode on the translucent on-screen gamepad (`D-108`).
package enum PadStickBehavior: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    /// Spawns centered at initial thumb contact (zero jump) and tethers smoothly past the rim.
    case floatingTethered
    /// Classic anchored thumbstick base.
    case fixedAnchored
}

/// Hybrid overlay density preset (`Full pad + mouse` vs `Left stick + mouse`).
package enum HybridPreset: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case fullPadAndMouse
    case leftStickAndMouse
}

/// Visibility mode for the floating quick-controls pill over live video.
package enum QuickPillVisibility: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case autoFade
    case alwaysSubtle
    case hidden
}

/// Canonical opacity bounds for superimposed touch overlays (`D-108`, errata §1.1).
package enum OverlayOpacityBounds {
    package static let minOpacity: Double = 0.15
    package static let maxOpacity: Double = 0.90
    package static let defaultOpacity: Double = 0.40
    package static let activeOpacity: Double = 0.75
    package static let idlePillOpacity: Double = 0.24

    package static func clamp(_ value: Double) -> Double {
        min(max(value, minOpacity), maxOpacity)
    }
}
