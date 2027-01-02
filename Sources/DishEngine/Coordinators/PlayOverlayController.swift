// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Sibling Play Command Overlay controller shared cleanly by BOTH Satellite
/// and Moonlight live picture surfaces (eliminating `hasExternalActivePicture`).
/// Owns `PlayOverlayStack` and the 4 s inactivity auto-hide timer via injected
/// `Ticker` so unit tests run deterministically in < 0.5 ms with zero `Task.sleep`.
@MainActor
@Observable
package final class PlayOverlayController {
    package static let defaultAutoHideSeconds: TimeInterval = 4

    package private(set) var stack = PlayOverlayStack()
    package private(set) var isOverlayVisible = false

    @ObservationIgnored package var autoHideDuration: TimeInterval
    @ObservationIgnored private let ticker: any Ticker
    @ObservationIgnored private var isActivePicture: @MainActor () -> Bool
    @ObservationIgnored private var voiceOverActive = false

    package init(
        ticker: any Ticker,
        autoHideDuration: TimeInterval = PlayOverlayController.defaultAutoHideSeconds,
        isActivePicture: @escaping @MainActor () -> Bool = { false }
    ) {
        self.ticker = ticker
        self.autoHideDuration = autoHideDuration
        self.isActivePicture = isActivePicture
    }

    package func bindActivePicture(_ check: @escaping @MainActor () -> Bool) {
        isActivePicture = check
    }

    package func perform(_ intent: PlayOverlayIntent) {
        switch intent {
        case .toggle: toggle()
        case let .summon(focus): summon(initialFocus: focus)
        case .dismiss: dismiss()
        case let .openSubmenu(submenu, opener): openSubmenu(submenu, from: opener)
        case let .closeSubmenu(submenu): closeSubmenu(submenu)
        case let .toggleSubmenu(submenu, opener): toggleSubmenu(submenu, from: opener)
        case let .openConfirmation(confirm): openConfirmation(confirm)
        case .dismissConfirmation: dismissConfirmation()
        case let .popBack(summon): popBack(summonWhenEmpty: summon)
        case let .setHold(hold, active): setHold(hold, active: active)
        case .noteInteraction: noteInteraction()
        case let .setVoiceOverActive(active): setVoiceOverActive(active)
        }
    }

    package func toggle() {
        if stack.isCommandBarVisible {
            dismiss()
        } else {
            summon()
        }
    }

    package func summon(initialFocus: PlayOverlayControlID? = nil) {
        apply(.summonCommandBar(initialFocus: initialFocus))
    }

    package func dismiss() {
        apply(.dismissAll)
    }

    package func openSubmenu(_ submenu: PlayOverlaySubmenu, from opener: PlayOverlayControlID?) {
        apply(.openSubmenu(submenu, from: opener))
    }

    package func closeSubmenu(_ submenu: PlayOverlaySubmenu) {
        apply(.closeSubmenu(submenu))
    }

    package func toggleSubmenu(_ submenu: PlayOverlaySubmenu, from opener: PlayOverlayControlID?) {
        apply(.toggleSubmenu(submenu, from: opener))
    }

    package func openConfirmation(_ confirmation: PlayOverlayConfirmation) {
        apply(.openConfirmation(confirmation))
    }

    /// Idempotent confirmation dismissal: pops ONLY `.confirmation` layers and
    /// NEVER collapses `.commandBar` beneath (`IOS-B1`).
    package func dismissConfirmation() {
        apply(.dismissConfirmation)
    }

    package func popBack(summonWhenEmpty: Bool = false) {
        apply(.popBack(summonWhenEmpty: summonWhenEmpty))
    }

    package func setHold(_ hold: OverlayAutoHideHold, active: Bool) {
        apply(.setHold(hold, active: active))
    }

    /// Releases transient pointer-hover and keyboard-focus holds on scene
    /// deactivation or backgrounding without touching VoiceOver or modal holds (`IOS-6`).
    package func clearTransientHolds() {
        setHold(.hover, active: false)
        setHold(.keyboardFocus, active: false)
    }

    package func noteInteraction() {
        apply(.noteInteraction)
    }

    package func setVoiceOverActive(_ active: Bool) {
        voiceOverActive = active
        apply(.setHold(.voiceOver, active: active))
    }

    package func resetForSessionEnd() {
        ticker.stop()
        apply(.sessionEnded)
    }

    private func apply(_ event: PlayOverlayEvent) {
        var next = stack
        let effect = reducePlayOverlay(&next, event)
        if next != stack {
            stack = next
        }
        if isOverlayVisible != next.isCommandBarVisible {
            isOverlayVisible = next.isCommandBarVisible
        }
        switch effect {
        case .armAutoHide:
            armAutoHideIfEligible()
        case .cancelAutoHide:
            ticker.stop()
        case .none:
            break
        }
    }

    private func armAutoHideIfEligible() {
        ticker.stop()
        guard isActivePicture(),
              stack.isCommandBarVisible,
              !stack.isAutoHideHeld,
              !voiceOverActive else { return }
        let interval = max(autoHideDuration, 0.05)
        ticker.start(every: interval) { [weak self] in
            self?.handleAutoHideTick()
        }
    }

    private func handleAutoHideTick() {
        ticker.stop()
        guard isActivePicture(),
              stack.isCommandBarVisible,
              !stack.isAutoHideHeld,
              !voiceOverActive else { return }
        apply(.autoHideFired)
    }
}
