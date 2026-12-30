// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// The Play command overlay's intents, one case per event of `PlayOverlayController`.
package enum PlayOverlayIntent {
    case toggle
    case summon(initialFocus: PlayOverlayControlID?)
    case dismiss
    case openSubmenu(PlayOverlaySubmenu, from: PlayOverlayControlID?)
    case closeSubmenu(PlayOverlaySubmenu)
    case toggleSubmenu(PlayOverlaySubmenu, from: PlayOverlayControlID?)
    case openConfirmation(PlayOverlayConfirmation)
    case dismissConfirmation
    case popBack(summonWhenEmpty: Bool)
    case setHold(OverlayAutoHideHold, active: Bool)
    case noteInteraction
    case setOverlayPaused(Bool)
    case setVoiceOverActive(Bool)
}

/// Grouped live video/audio quick-settings intents (`D-103`, `D-110`).
package enum LiveQuickSettingsIntent {
    case update((inout StreamQuickSettings) -> Void)
    case updateDebounced((inout StreamQuickSettings) -> Void)
    case flushDebounced
    case cancelDebounced
    case resetAll
    case resetVideo
    case resetAudio
    case saveForCurrentGame
    case saveForCurrentPc
    case saveVideoForCurrentGame
    case saveVideoForCurrentPc
    case saveAudioForCurrentGame
    case saveAudioForCurrentPc
}

/// Grouped live desktop/KBM/virtual-mouse intents (`D-99`, `LH-XPLAT-10`).
package enum DesktopInputIntent {
    case keyboard(down: Bool, hidUsage: UInt16, modifiers: UInt8)
    case text(String)
    case pointerAbs(xNorm: Float, yNorm: Float, buttons: UInt8)
    case pointerRel(dx: Int16, dy: Int16, buttons: UInt8, scrollV: Int16, scrollH: Int16)
    case touch([Protocol7Wire.TouchContact])
    case pen(Protocol7Wire.PenEvent)
    case toggleSessionInputMode
    case setTouchStyle(DesktopTouchStyle)
    case startHardware
    case stopHardware
    case setHardwareOverlayVisible(Bool)
    case setTvOverlayOrShellFocused(Bool)
    case setVirtualMouseKeyboardHandler((@MainActor () -> Void)?)
}

/// Grouped per-PC screen, sound and cast intents.
package enum PlayScreenIntent {
    case setVideoTarget(String)
    case setSoundHere(Bool)
    case setSoundOff
    case setSoundWithPicture
    case stopStreaming
    case closeApp(String)
    case forceCloseApp(String)
    case startTargetsPolling
    case stopTargetsPolling
    case setLocalAudioMuted(Bool)
    case setAudioRoute(PlayAudioRouteChoice)
    case setAudioSource(ScreenAudioSourceV8)
    case setCastOverlayMode(CastOverlayMode)
}

/// Grouped per-PC multi-stream intents (`MS-IOS-05`).
package enum MultiStreamIntent {
    case clearMultiStreamConflict
    case joinMultiStream(mode: MultiStreamJoinMode, appId: String?)
    case switchMultiStreamDisplay(String)
    case updateStreamInputPolicy(StreamInputPolicyDto, streamId: String)
    case stopPeerStream(String)
    case setRosterPanicMute(Bool)
    case refreshHostDisplays
    case refreshStreamsRoster
}
