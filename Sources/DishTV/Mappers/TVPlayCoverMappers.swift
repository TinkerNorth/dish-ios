// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI

/// Equatable focus/chrome ownership key observed by `TVPlayCover` so
/// transitions where `chromeOpen` stays `true -> true` (such as command overlay
/// dismissing while an actionable status banner remains visible) still move
/// tvOS focus deterministically to `.banner`.
package struct TVChromeOwnershipKey: Equatable, Sendable {
    package let overlayVisible: Bool
    package let interactiveChrome: Bool
    package let bannerActionable: Bool

    package init(overlayVisible: Bool, interactiveChrome: Bool, bannerActionable: Bool) {
        self.overlayVisible = overlayVisible
        self.interactiveChrome = interactiveChrome
        self.bannerActionable = bannerActionable
    }

    package var chromeOpen: Bool {
        overlayVisible || interactiveChrome
    }

    package var shouldFocusBanner: Bool {
        bannerActionable && !overlayVisible
    }
}

/// Pure title derivation for `TVPlayCover` confirmation dialogs backed by `PlayOverlayStack`.
package func tvConfirmDialogTitle(
    _ confirm: PlayOverlayConfirmation?,
    screenPlay: ScreenPlayFacts,
    words: L10n = .app
) -> String {
    switch confirm {
    case let .closeApp(_, name): words.closeAppConfirmTitle(name)
    case let .forceCloseApp(_, name): words.forceCloseConfirmTitle(name)
    case .discardPendingChanges: words.discardPendingChangesTitle
    case nil: words.forceCloseConfirmTitle(tvForceCloseAppName(screenPlay, words: words))
    }
}

/// Pure body derivation for `TVPlayCover` confirmation dialogs backed by `PlayOverlayStack`.
package func tvConfirmDialogMessage(
    _ confirm: PlayOverlayConfirmation?,
    screenPlay: ScreenPlayFacts,
    words: L10n = .app
) -> String {
    switch confirm {
    case let .closeApp(_, name):
        let viewers = screenPlay.pictureMultiStreamFacts.activeViewerCount
        if viewers > 1 {
            return words.closesAppForAllViewers(name, viewers)
        }
        return paragraph(words.closeAppConfirmBody, words.closeAppStopsEverywhereNote)
    case let .forceCloseApp(_, name):
        return words.unsavedProgressWillBeLost(name)
    case .discardPendingChanges:
        return words.discardPendingChangesMessage
    case nil:
        return ""
    }
}
