// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI

/// Non-View action builder for `TVPlayCover` keeping the Play Surface view thin
/// and well below V15's per-view store member ceiling.
@MainActor
struct TVPlayActionRouter {
    let playStore: PlaySessionStore

    func makeOverlayActions(
        popTopLayer: @escaping @MainActor () -> Void
    ) -> TVOverlayActions {
        TVOverlayActions(
            resume: { playStore.performOverlay(.dismiss) },
            leaveStream: playStore.leavePlayCover,
            requestCloseApp: { appId in
                let name = playStore.activePictureFacts.appName ?? appId
                playStore.performOverlay(.openConfirmation(.closeApp(appId: appId, appName: name)))
            },
            requestForceCloseApp: { appId in
                let overlay = playStore.playOverlayFacts
                let picture = playStore.activePictureFacts
                let name = overlay.stillRunningAppName ?? picture.appName ?? appId
                playStore.performOverlay(.openConfirmation(.forceCloseApp(appId: appId, appName: name)))
            },
            toggleInputMode: { playStore.performDesktopInput(.toggleSessionInputMode) },
            openKeyboard: { playStore.performOverlay(.openSubmenu(.keyboard, from: .keyboard)) },
            toggleSwitchApp: {
                if playStore.playOverlayFacts.stack.activeSubmenu == .switchApp {
                    popTopLayer()
                } else {
                    playStore.performOverlay(.openSubmenu(.switchApp, from: .switchApp))
                }
            },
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
