// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure Play input-ownership reducer (`arch/03` Phase 0, `D-113`, `LH-XPLAT-10`,
// `LH-XPLAT-11`). Guarantees strict tvOS Focus-vs-PadFeed mutual exclusion,
// zero gamepad UI navigation on iOS/iPadOS, and Desktop Mode touch survival
// when physical controllers attach on iPhone/iPad.

import Foundation

/// Apple form-factor family governing D-113 input-ownership laws.
package enum DishPlatformFamily: Equatable, Hashable, Sendable {
    case iPhone
    case iPad
    case tvOS
}

/// Authoritative input routing mode for all physical `PadFeed`s.
package enum PadFeedOwnershipMode: Equatable, Hashable, Sendable {
    /// Normal controller bridge (not in Play surface): raw pass-through, no Play chords.
    case bridgePassThrough
    /// Live unobstructed Play in Game Mode: forwards reports/motion/touchpad with zero-leak chords.
    case playGameWithChords
    /// Live unobstructed Play in Desktop Mode (tvOS): suppresses raw host gamepad/motion/touchpad
    /// and feeds `DesktopVirtualMouseDriver` + zero-leak Play chords.
    case playDesktopVirtualMouse
    /// UI/Overlay/Shell owns input or app is inactive: suppresses ALL host gamepad/motion/touchpad
    /// forwarding and flushes neutral `.released`.
    case suppressedForUi
}

/// Inputs to `resolveInputOwnership(_:)`.
package struct InputOwnershipFacts: Equatable, Sendable {
    package var platform: DishPlatformFamily
    package var isPlaySurfaceActive: Bool
    package var isSceneActive: Bool
    package var sessionMode: SessionInputMode
    package var overlayBlockingInput: Bool
    package var shellHasModalOrFocus: Bool
    package var hasPhysicalController: Bool
    package var hasOnScreenPadBound: Bool
    package var rememberedTouchMode: PlayControlMode?

    package init(
        platform: DishPlatformFamily,
        isPlaySurfaceActive: Bool = false,
        isSceneActive: Bool = true,
        sessionMode: SessionInputMode = .game,
        overlayBlockingInput: Bool = false,
        shellHasModalOrFocus: Bool = false,
        hasPhysicalController: Bool = false,
        hasOnScreenPadBound: Bool = false,
        rememberedTouchMode: PlayControlMode? = nil
    ) {
        self.platform = platform
        self.isPlaySurfaceActive = isPlaySurfaceActive
        self.isSceneActive = isSceneActive
        self.sessionMode = sessionMode
        self.overlayBlockingInput = overlayBlockingInput
        self.shellHasModalOrFocus = shellHasModalOrFocus
        self.hasPhysicalController = hasPhysicalController
        self.hasOnScreenPadBound = hasOnScreenPadBound
        self.rememberedTouchMode = rememberedTouchMode
    }
}

/// Pure output plan applied atomically to `PadFeed`, `TVPlayInputHost`, and `PlayCover`.
package struct InputOwnershipPlan: Equatable, Sendable {
    package var padFeedMode: PadFeedOwnershipMode
    /// tvOS `GCEventViewController.controllerUserInteractionEnabled`.
    /// INVARIANT (tvOS): `tvControllerUserInteractionEnabled == (padFeedMode == .suppressedForUi)`.
    package var tvControllerUserInteractionEnabled: Bool
    package var hardwareKbmForwardingEnabled: Bool
    package var desktopVirtualMouseEnabled: Bool
    package var resolvedTouchControlMode: PlayControlMode
    package var shouldFlushNeutralGamepad: Bool

    package init(
        padFeedMode: PadFeedOwnershipMode,
        tvControllerUserInteractionEnabled: Bool,
        hardwareKbmForwardingEnabled: Bool,
        desktopVirtualMouseEnabled: Bool,
        resolvedTouchControlMode: PlayControlMode,
        shouldFlushNeutralGamepad: Bool
    ) {
        self.padFeedMode = padFeedMode
        self.tvControllerUserInteractionEnabled = tvControllerUserInteractionEnabled
        self.hardwareKbmForwardingEnabled = hardwareKbmForwardingEnabled
        self.desktopVirtualMouseEnabled = desktopVirtualMouseEnabled
        self.resolvedTouchControlMode = resolvedTouchControlMode
        self.shouldFlushNeutralGamepad = shouldFlushNeutralGamepad
    }
}

/// Pure cross-platform input ownership resolver (`D-113`, `LH-XPLAT-10`, `LH-XPLAT-11`).
package func resolveInputOwnership(_ facts: InputOwnershipFacts) -> InputOwnershipPlan {
    let touchMode = resolveTouchControlMode(facts)
    if !facts.isSceneActive {
        return InputOwnershipPlan(
            padFeedMode: .suppressedForUi,
            tvControllerUserInteractionEnabled: facts.platform == .tvOS,
            hardwareKbmForwardingEnabled: false,
            desktopVirtualMouseEnabled: false,
            resolvedTouchControlMode: touchMode,
            shouldFlushNeutralGamepad: true
        )
    }
    switch facts.platform {
    case .tvOS:
        return resolveTvOwnership(facts)
    case .iPhone, .iPad:
        return resolveMobileOwnership(facts, touchMode: touchMode)
    }
}

private func resolveTvOwnership(_ facts: InputOwnershipFacts) -> InputOwnershipPlan {
    if !facts.isPlaySurfaceActive || facts.overlayBlockingInput || facts.shellHasModalOrFocus {
        return InputOwnershipPlan(
            padFeedMode: .suppressedForUi,
            tvControllerUserInteractionEnabled: true,
            hardwareKbmForwardingEnabled: false,
            desktopVirtualMouseEnabled: false,
            resolvedTouchControlMode: .none,
            shouldFlushNeutralGamepad: true
        )
    }
    let isDesktop = facts.sessionMode == .desktop
    return InputOwnershipPlan(
        padFeedMode: isDesktop ? .playDesktopVirtualMouse : .playGameWithChords,
        tvControllerUserInteractionEnabled: false,
        hardwareKbmForwardingEnabled: true,
        desktopVirtualMouseEnabled: isDesktop,
        resolvedTouchControlMode: .none,
        shouldFlushNeutralGamepad: false
    )
}

private func resolveMobileOwnership(
    _ facts: InputOwnershipFacts,
    touchMode: PlayControlMode
) -> InputOwnershipPlan {
    guard facts.isPlaySurfaceActive else {
        return InputOwnershipPlan(
            padFeedMode: .bridgePassThrough,
            tvControllerUserInteractionEnabled: false,
            hardwareKbmForwardingEnabled: false,
            desktopVirtualMouseEnabled: false,
            resolvedTouchControlMode: touchMode,
            shouldFlushNeutralGamepad: false
        )
    }
    if facts.overlayBlockingInput {
        return InputOwnershipPlan(
            padFeedMode: .suppressedForUi,
            tvControllerUserInteractionEnabled: false,
            hardwareKbmForwardingEnabled: false,
            desktopVirtualMouseEnabled: false,
            resolvedTouchControlMode: touchMode,
            shouldFlushNeutralGamepad: true
        )
    }
    return InputOwnershipPlan(
        padFeedMode: .playGameWithChords,
        tvControllerUserInteractionEnabled: false,
        hardwareKbmForwardingEnabled: true,
        desktopVirtualMouseEnabled: false,
        resolvedTouchControlMode: touchMode,
        shouldFlushNeutralGamepad: false
    )
}

/// Resolves iPhone/iPad touch control mode (`LH-XPLAT-11`): Desktop Mode ALWAYS
/// prefers touch pointer (`.directTouch` on iPad, `.trackpad` on iPhone) BEFORE
/// checking `hasPhysicalController`, because iOS/iPadOS has no gamepad virtual mouse.
private func resolveTouchControlMode(_ facts: InputOwnershipFacts) -> PlayControlMode {
    if facts.platform == .tvOS {
        return .none
    }
    if let remembered = facts.rememberedTouchMode {
        return remembered
    }
    if facts.sessionMode == .desktop {
        return facts.platform == .iPad ? .directTouch : .trackpad
    }
    if facts.hasPhysicalController {
        return .none
    }
    return facts.hasOnScreenPadBound ? .gamepad : .none
}
