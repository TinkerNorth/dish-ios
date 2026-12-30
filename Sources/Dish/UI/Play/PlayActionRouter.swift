// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine

/// The Play surface's actions on iPhone and iPad, each an intent on
/// `PlaySessionStore` or `ControllersStore` or an event to navigation. It
/// holds stores, so the store rules read it as they read a view
/// (`StoreUsePurityTests`).
@MainActor
struct PlayActionRouter {
    let playStore: PlaySessionStore
    let controllersStore: ControllersStore
    let navigation: NavigationStore

    func makeActions(
        skin: PadSkin,
        orientation: PadArrangeOrientation,
        picture: ActivePictureFacts
    ) -> PlayActions {
        var result = makeCorePlayActions(skin: skin, orientation: orientation, picture: picture)
        wireDesktopAndQuickSettings(&result)
        result.overlaySheets = makeOverlaySheetActions(pcId: picture.pcId)
        return result
    }

    private func wireDesktopAndQuickSettings(_ result: inout PlayActions) {
        result.toggleInputMode = { playStore.performDesktopInput(.toggleSessionInputMode) }
        result.setDesktopTouchStyle = { playStore.performDesktopInput(.setTouchStyle($0)) }
        result.switchPictureApp = playStore.switchActivePictureApp
        result.sendDesktopKey = { playStore.performDesktopInput(.keyboard(down: $0, hidUsage: $1, modifiers: $2)) }
        result.sendDesktopText = { playStore.performDesktopInput(.text($0)) }
        result.sendDesktopPointerAbs = { playStore.performDesktopInput(.pointerAbs(xNorm: $0, yNorm: $1, buttons: $2)) }
        result.sendDesktopPointerRel = {
            playStore.performDesktopInput(.pointerRel(dx: $0, dy: $1, buttons: $2, scrollV: $3, scrollH: $4))
        }
        result.sendDesktopTouch = { playStore.performDesktopInput(.touch($0)) }
        result.sendDesktopPen = { playStore.performDesktopInput(.pen($0)) }
        result.updateViewportTransform = { playStore.updatePictureViewportTransform(zoom: $0, panX: $1, panY: $2) }
        result.updateQuickSettings = { playStore.performQuickSettings(.update($0)) }
        result.resetQuickSettings = { playStore.performQuickSettings(.resetAll) }
        result.saveSessionForGame = { playStore.performQuickSettings(.saveForCurrentGame) }
        result.saveSessionForPc = { playStore.performQuickSettings(.saveForCurrentPc) }
        result.applyDiagnosticFix = playStore.applyActivePictureDiagnosticFix
        result.noteOverlayInteraction = { playStore.performOverlay(.noteInteraction) }
    }

    private func makeCorePlayActions(
        skin: PadSkin,
        orientation: PadArrangeOrientation,
        picture: ActivePictureFacts
    ) -> PlayActions {
        PlayActions(
            pad: { playStore.onScreenPad($0) },
            touch: { playStore.onScreenTouch($0) },
            tap: playStore.tapOnScreenTouchpad,
            stop: { navigation.send(.closePlay) },
            selectSkin: controllersStore.setPadSkin,
            updateCluster: { cluster, layout in
                controllersStore.updatePadCluster(
                    skin: skin,
                    orientation: orientation,
                    cluster: cluster,
                    offsetX: layout.offsetX,
                    offsetY: layout.offsetY,
                    scale: layout.scale,
                    visible: layout.visible
                )
            },
            resetArrangement: { controllersStore.resetPadArrange(skin: skin, orientation: orientation) },
            setOverlayOpacity: playStore.setPlayOverlayOpacity,
            setStickBehavior: playStore.setPadStickBehavior,
            setPadHaptics: playStore.setPadHapticsEnabled,
            setHybridPreset: playStore.setPadHybridPreset,
            selectControlMode: { selectControlMode($0, picture: picture) },
            reconnect: playStore.reconnectPlayTarget,
            selectScreen: { navigation.send(.openPlay($0)) },
            togglePictureSound: playStore.togglePicturePlaySound,
            toggleTelemetryHud: playStore.cyclePictureTelemetryHudMode,
            closePictureApp: playStore.closeActivePictureApp,
            forceClosePictureApp: playStore.forceCloseActivePictureApp,
            dismissStillRunning: playStore.dismissActiveStillRunningNotice,
            toggleOverlay: { playStore.performOverlay(.toggle) },
            summonOverlay: { playStore.performOverlay(.summon(initialFocus: nil)) },
            dismissOverlay: { playStore.performOverlay(.dismiss) },
            setOverlayPaused: { playStore.performOverlay(.setOverlayPaused($0)) }
        )
    }

    private func makeOverlaySheetActions(pcId: String?) -> PlayOverlaySheetActions {
        guard let pcId else { return PlayOverlaySheetActions() }
        return PlayOverlaySheetActions(
            setLocalAudioMuted: { playStore.performScreen(.setLocalAudioMuted($0), on: pcId) },
            setAudioStreamRoute: { playStore.performScreen(.setAudioRoute($0), on: pcId) },
            setAudioStreamSource: { playStore.performScreen(.setAudioSource($0), on: pcId) },
            selectVideoTarget: { playStore.performScreen(.setVideoTarget($0), on: pcId) },
            pullScreenHere: { playStore.showScreenHere(on: pcId) },
            stopStreamingOnTv: { playStore.performScreen(.stopStreaming, on: pcId) },
            startTargetsPolling: { playStore.performScreen(.startTargetsPolling, on: pcId) },
            stopTargetsPolling: { playStore.performScreen(.stopTargetsPolling, on: pcId) },
            switchMultiStreamDisplay: { playStore.performMultiStream(.switchMultiStreamDisplay($0), on: pcId) },
            updateStreamInputPolicy: { playStore.performMultiStream(.updateStreamInputPolicy($1, streamId: $0), on: pcId) },
            kickPeerStream: { playStore.performMultiStream(.stopPeerStream($0), on: pcId) },
            setRosterPanicMute: { playStore.performMultiStream(.setRosterPanicMute($0), on: pcId) },
            refreshStreamsRoster: { playStore.performMultiStream(.refreshStreamsRoster, on: pcId) },
            openSubmenu: { playStore.performOverlay(.openSubmenu($0, from: $1)) },
            closeSubmenu: { playStore.performOverlay(.closeSubmenu($0)) },
            openConfirmation: { playStore.performOverlay(.openConfirmation($0)) },
            dismissConfirmation: { playStore.performOverlay(.dismissConfirmation) },
            popOverlayBack: { playStore.performOverlay(.popBack(summonWhenEmpty: false)) },
            saveVideoForGame: { playStore.performQuickSettings(.saveVideoForCurrentGame) },
            saveVideoForPc: { playStore.performQuickSettings(.saveVideoForCurrentPc) },
            resetVideoQuickSettings: { playStore.performQuickSettings(.resetVideo) },
            saveAudioForGame: { playStore.performQuickSettings(.saveAudioForCurrentGame) },
            saveAudioForPc: { playStore.performQuickSettings(.saveAudioForCurrentPc) },
            resetAudioQuickSettings: { playStore.performQuickSettings(.resetAudio) }
        )
    }

    private func selectControlMode(_ mode: PlayControlMode, picture: ActivePictureFacts) {
        if let pcId = picture.pcId {
            playStore.rememberPlayControlMode(mode, for: pcId, appId: picture.appId)
        }
        navigation.send(.openPlay(mode.showsGamepad ? .gamepad : .picture))
    }
}
