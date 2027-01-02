// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure LIFO Play Overlay stack reducer (`arch/03` Phase 0, `NAV-IOS-1..5`,
// `NAV-TVOS-1..4`). Single source of truth for command bar visibility, active
// submenus/drawers/sheets, confirmations, auto-hide holds, and tvOS focus return.

import Foundation

/// Focusable command-bar control identifier for deterministic tvOS/keyboard return focus.
package enum PlayOverlayControlID: String, Hashable, Sendable, CaseIterable {
    case resume
    case leaveStream
    case closeApp
    case inputMode
    case keyboard
    case controls
    case switchApp
    case moveScreen
    case viewers
    case sound
    case soundBadge
    case dismiss
    case telemetry
    case quickSettings
}

/// Submenu, popover, sheet, or drawer stacked above the Play Command Overlay.
package enum PlayOverlaySubmenu: Hashable, Sendable {
    case quickSettings
    case audioStream
    case destination
    case roster
    case controls
    case arrange
    case switchApp
    case keyboard
}

/// Modal confirmation stacked above Play chrome without mutating command-bar visibility.
package enum PlayOverlayConfirmation: Equatable, Hashable, Sendable {
    case closeApp(appId: String, appName: String)
    case forceCloseApp(appId: String, appName: String)
    case discardPendingChanges
}

/// One stacked layer above the Play Command Overlay bar.
package enum PlayOverlayLayer: Equatable, Hashable, Sendable {
    case submenu(PlayOverlaySubmenu, returnFocus: PlayOverlayControlID?)
    case confirmation(PlayOverlayConfirmation)

    package var isSubmenu: Bool {
        if case .submenu = self {
            return true
        }
        return false
    }

    package var isConfirmation: Bool {
        if case .confirmation = self {
            return true
        }
        return false
    }
}

/// External non-layer reason pausing the 4 s Play overlay auto-hide timer.
package enum OverlayAutoHideHold: Hashable, Sendable {
    case voiceOver
    case modalSheet
    case modeSwitch
    case hover
    case keyboardFocus
}

/// Pure view-side aggregator converting pointer hover across the top bar and
/// dock plus keyboard focus on command-bar controls into overlay auto-hide
/// holds (`IOS-6`).
package struct PlayOverlayHoldState: Equatable, Sendable {
    package var topBarHovered = false
    package var dockHovered = false
    package var focusedControl: PlayOverlayControlID?

    package init(
        topBarHovered: Bool = false,
        dockHovered: Bool = false,
        focusedControl: PlayOverlayControlID? = nil
    ) {
        self.topBarHovered = topBarHovered
        self.dockHovered = dockHovered
        self.focusedControl = focusedControl
    }

    package var hoverHeld: Bool {
        topBarHovered || dockHovered
    }

    package var keyboardFocusHeld: Bool {
        focusedControl != nil
    }

    package mutating func setTopBarHovered(_ hovered: Bool) {
        topBarHovered = hovered
    }

    package mutating func setDockHovered(_ hovered: Bool) {
        dockHovered = hovered
    }

    package mutating func setFocusedControl(_ control: PlayOverlayControlID?) {
        focusedControl = control
    }

    package mutating func clearAll() {
        topBarHovered = false
        dockHovered = false
        focusedControl = nil
    }
}

/// Timer side effect emitted by `reducePlayOverlay`.
package enum PlayOverlayTimerEffect: Equatable, Sendable {
    case armAutoHide
    case cancelAutoHide
    case none
}

/// Events accepted by `reducePlayOverlay`.
package enum PlayOverlayEvent: Equatable, Sendable {
    case summonCommandBar(initialFocus: PlayOverlayControlID? = nil)
    case openSubmenu(PlayOverlaySubmenu, from: PlayOverlayControlID? = nil)
    case closeSubmenu(PlayOverlaySubmenu)
    case toggleSubmenu(PlayOverlaySubmenu, from: PlayOverlayControlID? = nil)
    case openConfirmation(PlayOverlayConfirmation)
    case dismissConfirmation
    case setHold(OverlayAutoHideHold, active: Bool)
    case popBack(summonWhenEmpty: Bool = false, defaultFocus: PlayOverlayControlID = .leaveStream)
    case noteInteraction
    case autoHideFired
    case dismissAll
    case sessionEnded
}

/// Single authoritative Play overlay stack state shared by iOS, iPadOS, and tvOS.
package struct PlayOverlayStack: Equatable, Sendable {
    package var isCommandBarVisible = false
    package var layers: [PlayOverlayLayer] = []
    package var holds: Set<OverlayAutoHideHold> = []
    package var returnFocus: PlayOverlayControlID?

    package init(
        isCommandBarVisible: Bool = false,
        layers: [PlayOverlayLayer] = [],
        holds: Set<OverlayAutoHideHold> = [],
        returnFocus: PlayOverlayControlID? = nil
    ) {
        self.isCommandBarVisible = isCommandBarVisible
        self.layers = layers
        self.holds = holds
        self.returnFocus = returnFocus
    }

    package var activeSubmenu: PlayOverlaySubmenu? {
        for layer in layers.reversed() {
            if case let .submenu(submenu, _) = layer {
                return submenu
            }
        }
        return nil
    }

    package var activeConfirmation: PlayOverlayConfirmation? {
        for layer in layers.reversed() {
            if case let .confirmation(confirmation) = layer {
                return confirmation
            }
        }
        return nil
    }

    package var isBlockingRemoteInput: Bool {
        isCommandBarVisible || !layers.isEmpty
    }

    package var isEmpty: Bool {
        !isBlockingRemoteInput
    }

    package var isAutoHideHeld: Bool {
        !holds.isEmpty || !layers.isEmpty
    }

    package var shouldAutoHideTimerRun: Bool {
        isCommandBarVisible && !isAutoHideHeld
    }
}

/// Pure non-mutating wrapper over `reducePlayOverlay(_:_:)`.
package func reducePlayOverlay(
    _ state: PlayOverlayStack,
    _ event: PlayOverlayEvent
) -> (state: PlayOverlayStack, effect: PlayOverlayTimerEffect) {
    var copy = state
    let effect = reducePlayOverlay(&copy, event)
    return (copy, effect)
}

/// Authoritative Play overlay transition function.
/// `setHold` and `openConfirmation` NEVER fabricate `isCommandBarVisible = true`.
package func reducePlayOverlay(
    _ state: inout PlayOverlayStack,
    _ event: PlayOverlayEvent
) -> PlayOverlayTimerEffect {
    switch event {
    case let .summonCommandBar(initialFocus):
        state.isCommandBarVisible = true
        state.returnFocus = initialFocus ?? .leaveStream
        return timerEffect(for: state)
    case let .openSubmenu(submenu, opener):
        return applyOpenSubmenu(&state, submenu: submenu, opener: opener)
    case let .closeSubmenu(submenu):
        return applyCloseSubmenu(&state, submenu: submenu)
    case let .toggleSubmenu(submenu, opener):
        return applyToggleSubmenu(&state, submenu: submenu, opener: opener)
    case let .openConfirmation(confirmation):
        state.layers.removeAll(where: \.isConfirmation)
        state.layers.append(.confirmation(confirmation))
        return .cancelAutoHide
    case .dismissConfirmation:
        state.layers.removeAll(where: \.isConfirmation)
        return timerEffect(for: state)
    case let .setHold(hold, active):
        if active {
            state.holds.insert(hold)
        } else {
            state.holds.remove(hold)
        }
        return timerEffect(for: state)
    case let .popBack(summonWhenEmpty, defaultFocus):
        return applyPopBack(&state, summonWhenEmpty: summonWhenEmpty, defaultFocus: defaultFocus)
    case .noteInteraction:
        return timerEffect(for: state)
    case .autoHideFired:
        guard state.shouldAutoHideTimerRun else { return .none }
        state.isCommandBarVisible = false
        state.holds.subtract(transientCommandBarHolds)
        return .cancelAutoHide
    case .dismissAll:
        state.isCommandBarVisible = false
        state.layers.removeAll()
        state.holds.subtract(transientCommandBarHolds)
        return .cancelAutoHide
    case .sessionEnded:
        let keepVoiceOver = state.holds.contains(.voiceOver)
        state = PlayOverlayStack(holds: keepVoiceOver ? [.voiceOver] : [])
        return .cancelAutoHide
    }
}

private func applyOpenSubmenu(
    _ state: inout PlayOverlayStack,
    submenu: PlayOverlaySubmenu,
    opener: PlayOverlayControlID?
) -> PlayOverlayTimerEffect {
    if submenu != .keyboard, submenu != .arrange {
        state.isCommandBarVisible = true
    }
    if let opener {
        state.returnFocus = opener
    }
    state.layers.removeAll(where: \.isSubmenu)
    let insertIndex = state.layers.firstIndex(where: \.isConfirmation) ?? state.layers.endIndex
    state.layers.insert(.submenu(submenu, returnFocus: opener), at: insertIndex)
    return .cancelAutoHide
}

private func applyCloseSubmenu(
    _ state: inout PlayOverlayStack,
    submenu: PlayOverlaySubmenu
) -> PlayOverlayTimerEffect {
    for layer in state.layers {
        if case let .submenu(existing, returnFocus) = layer, existing == submenu, let returnFocus {
            state.returnFocus = returnFocus
        }
    }
    state.layers.removeAll { layer in
        if case let .submenu(existing, _) = layer {
            return existing == submenu
        }
        return false
    }
    return timerEffect(for: state)
}

/// The control that opened a submenu takes the top layer off while that
/// submenu is the active one, as Back does; otherwise it opens it.
private func applyToggleSubmenu(
    _ state: inout PlayOverlayStack,
    submenu: PlayOverlaySubmenu,
    opener: PlayOverlayControlID?
) -> PlayOverlayTimerEffect {
    guard state.activeSubmenu == submenu else {
        return applyOpenSubmenu(&state, submenu: submenu, opener: opener)
    }
    return applyPopBack(&state, summonWhenEmpty: false, defaultFocus: .leaveStream)
}

private func applyPopBack(
    _ state: inout PlayOverlayStack,
    summonWhenEmpty: Bool,
    defaultFocus: PlayOverlayControlID
) -> PlayOverlayTimerEffect {
    if let top = state.layers.last {
        state.layers.removeLast()
        if case let .submenu(_, returnFocus) = top, let returnFocus {
            state.returnFocus = returnFocus
        }
        return timerEffect(for: state)
    }
    if state.isCommandBarVisible {
        state.isCommandBarVisible = false
        state.holds.subtract(transientCommandBarHolds)
        return .cancelAutoHide
    }
    if summonWhenEmpty {
        state.isCommandBarVisible = true
        state.returnFocus = defaultFocus
        return timerEffect(for: state)
    }
    return .none
}

private let transientCommandBarHolds: Set<OverlayAutoHideHold> = [.hover, .keyboardFocus]

private func timerEffect(for state: PlayOverlayStack) -> PlayOverlayTimerEffect {
    state.shouldAutoHideTimerRun ? .armAutoHide : .cancelAutoHide
}
