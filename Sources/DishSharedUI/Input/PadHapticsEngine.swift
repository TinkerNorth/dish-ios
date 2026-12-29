// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
#if !os(tvOS)
import UIKit
#endif

/// Pre-prepared lightweight tactile feedback engine for translucent on-screen
/// gamepad buttons, floating thumbstick rim/deadzone transitions, and triggers.
@MainActor
package final class PadHapticsEngine {
    package static let shared = PadHapticsEngine()

    package var enabled = true

    #if !os(tvOS)
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let rigidImpact = UIImpactFeedbackGenerator(style: .rigid)
    private let selection = UISelectionFeedbackGenerator()
    #endif

    private init() {}

    package func prepare() {
        guard enabled else { return }
        #if !os(tvOS)
        lightImpact.prepare()
        rigidImpact.prepare()
        selection.prepare()
        #endif
    }

    package func buttonPress() {
        guard enabled else { return }
        #if !os(tvOS)
        rigidImpact.impactOccurred(intensity: 0.72)
        #endif
    }

    package func buttonRelease() {
        guard enabled else { return }
        #if !os(tvOS)
        lightImpact.impactOccurred(intensity: 0.35)
        #endif
    }

    package func stickRim() {
        guard enabled else { return }
        #if !os(tvOS)
        lightImpact.impactOccurred(intensity: 0.55)
        #endif
    }

    package func tick() {
        guard enabled else { return }
        #if !os(tvOS)
        selection.selectionChanged()
        #endif
    }
}
