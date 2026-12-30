// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI

/// The Play surface's command actions on Apple TV, each an intent on
/// `PlaySessionStore`. It holds a store, so the store rules read it as they
/// read a view (`StoreUsePurityTests`).
@MainActor
struct TVPlayActionRouter {
    let playStore: PlaySessionStore

    func makeOverlayActions() -> TVOverlayActions {
        TVOverlayActions(
            resume: { playStore.performOverlay(.dismiss) },
            leaveStream: playStore.leavePlayCover,
            requestCloseApp: { appId in
                let confirmation = tvCloseAppConfirmation(appId: appId, picture: playStore.activePictureFacts)
                playStore.performOverlay(.openConfirmation(confirmation))
            },
            requestForceCloseApp: { appId in
                let confirmation = tvForceCloseAppConfirmation(
                    appId: appId,
                    picture: playStore.activePictureFacts,
                    overlay: playStore.playOverlayFacts
                )
                playStore.performOverlay(.openConfirmation(confirmation))
            },
            toggleInputMode: { playStore.performDesktopInput(.toggleSessionInputMode) },
            openKeyboard: { playStore.performOverlay(.openSubmenu(.keyboard, from: .keyboard)) },
            toggleSwitchApp: { playStore.performOverlay(.toggleSubmenu(.switchApp, from: .switchApp)) },
            switchApp: { appId in
                playStore.performOverlay(.dismiss)
                playStore.switchActivePictureApp(appId)
            },
            openAudioDrawer: { playStore.performOverlay(.openSubmenu(.audioStream, from: .sound)) },
            openDestinationDrawer: { playStore.performOverlay(.openSubmenu(.destination, from: .moveScreen)) },
            openRosterDrawer: { playStore.performOverlay(.openSubmenu(.roster, from: .viewers)) },
            cycleTelemetry: playStore.cyclePictureTelemetryHudMode,
            openQuickSettings: { playStore.performOverlay(.openSubmenu(.quickSettings, from: .quickSettings)) },
            noteInteraction: { playStore.performOverlay(.noteInteraction) }
        )
    }

    func sendSpecialKey(usage: UInt16) {
        playStore.performDesktopInput(.keyboard(down: true, hidUsage: usage, modifiers: 0))
        playStore.performDesktopInput(.keyboard(down: false, hidUsage: usage, modifiers: 0))
    }

    func sendAltTab() {
        playStore.performDesktopInput(.keyboard(down: true, hidUsage: 0xE2, modifiers: HidToWin32Vk.modifierAlt))
        playStore.performDesktopInput(.keyboard(down: true, hidUsage: 0x2B, modifiers: HidToWin32Vk.modifierAlt))
        playStore.performDesktopInput(.keyboard(down: false, hidUsage: 0x2B, modifiers: HidToWin32Vk.modifierAlt))
        playStore.performDesktopInput(.keyboard(down: false, hidUsage: 0xE2, modifiers: 0))
    }

    func openForceCloseConfirm(picture: ActivePictureFacts, overlay: PlayOverlayFacts, words: L10n) {
        guard let appId = tvForceCloseAppId(picture: picture, overlay: overlay) else { return }
        let name = tvForceCloseAppName(picture: picture, overlay: overlay, words: words)
        playStore.performOverlay(.openConfirmation(.forceCloseApp(appId: appId, appName: name)))
    }
}
