// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

private enum TVPlayFocusTarget: Hashable {
    case sentinel
    case banner
}

private struct TVPendingDiscardActions {
    let apply: @MainActor () -> Void
    let discard: @MainActor () -> Void
}

/// Full-bleed zero-chrome-at-rest Apple TV Play Surface (`D-96..D-113`, `NAV-TVOS-1..12`):
/// - Single Menu owner in `TVPlayInputHost` (zero `.onExitCommand` double-fires)
/// - Canonical `PlayOverlayStack` for command bar, drawers, Switch App strip, keyboard, and confirmations
/// - Strict Focus Engine vs `PadFeed` mutual exclusion (`LH-XPLAT-10`)
/// - Bluetooth keyboard overlay sync (`NAV-TVOS-10`) and deterministic banner focus (`NAV-TVOS-12`).
package struct TVPlayCover: View {
    @Environment(PlaySessionStore.self) private var playStore

    @FocusState private var focusTarget: TVPlayFocusTarget?
    @State private var modeSwitchActive = false
    @State private var keyboardDraft = ""
    @State private var pendingQuickSettingsDiscard: TVPendingDiscardActions?

    private let words = L10n.app

    package init() {}

    package var body: some View {
        let picture = playStore.activePictureFacts
        let overlay = playStore.playOverlayFacts
        let chrome = tvPlayCoverChromeState(picture: picture, overlay: overlay, words: words)
        ZStack {
            DishTheme.pictureGround.ignoresSafeArea()
            videoHost(picture: picture, chrome: chrome)
            if chrome.showFocusSentinel {
                focusSentinel
            }
            if let pcId = picture.pcId, picture.telemetryHudEnabled {
                telemetryOverlay(pcId: pcId, picture: picture, overlayVisible: chrome.overlayVisible)
            }
            if let banner = chrome.banner {
                TVPlayBannerOverlay(
                    banner: banner,
                    onForceClose: { router.openForceCloseConfirm(picture: picture, overlay: overlay, words: words) },
                    onApplyFix: playStore.applyActivePictureDiagnosticFix,
                    onDismiss: playStore.dismissActiveStillRunningNotice
                )
                .focused($focusTarget, equals: .banner)
                #if os(tvOS)
                .onExitCommand(perform: popTopOverlayLayer)
                #endif
            }
            if chrome.overlayVisible {
                TVCommandOverlay(
                    picture: picture,
                    overlay: overlay,
                    returnFocus: overlay.stack.returnFocus,
                    showSwitchAppStrip: chrome.showSwitchAppStrip,
                    isSubmenuOpen: chrome.isBlockingSubmenuOpen,
                    actions: router.makeOverlayActions(popTopLayer: popTopOverlayLayer)
                )
                #if os(tvOS)
                .onExitCommand(perform: popTopOverlayLayer)
                #endif
            }
            if chrome.showNonSwitchSubmenu, let submenu = chrome.activeSubmenu {
                submenuOverlay(submenu, chrome: chrome, picture: picture, overlay: overlay)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { handleAppear(chromeOpen: chrome.chromeKey.chromeOpen) }
        .onDisappear(perform: handleDisappear)
        .onChange(of: chrome.chromeKey, initial: true) { _, key in
            syncChromeOwnership(key)
        }
        .onChange(of: modeSwitchActive) { _, switching in
            playStore.performOverlay(.setHold(.modeSwitch, active: switching))
        }
        .confirmationDialog(
            chrome.confirmTitle,
            isPresented: confirmPresentedBinding(chrome.activeConfirm),
            titleVisibility: .visible
        ) {
            confirmDialogButtons(chrome.activeConfirm)
        } message: {
            Text(chrome.confirmMessage)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.pictureSurface")
    }

    private var router: TVPlayActionRouter {
        TVPlayActionRouter(playStore: playStore)
    }

    private func videoHost(picture: ActivePictureFacts, chrome: TVPlayCoverChromeState) -> some View {
        #if os(tvOS)
        TVPlayInputHostView(
            frameSource: playStore.activePictureFrameSource(),
            takeLatestFrame: { playStore.takeLatestDecodedPictureFrame()?.asTuple },
            maxFps: picture.displayMaxFps,
            streamFps: chrome.streamFps,
            pacingMode: picture.quickSettings.pacingMode,
            overlayVisible: chrome.overlayVisible,
            drawerOrDialogOpen: chrome.interactiveChrome,
            inputMode: picture.sessionInputMode,
            callbacks: TVPlayHostCallbacks(
                onMenuPress: handleMenuPress,
                onSummonOverlay: summonOverlay,
                onModeSwitchChanged: { modeSwitchActive = $0 },
                onPointerRel: sendPointerRel,
                takeFormatDescription: currentFormatDescription
            )
        )
        .ignoresSafeArea()
        #else
        PictureSurfaceView(
            frameSource: playStore.activePictureFrameSource(),
            takeLatestFrame: { playStore.takeLatestDecodedPictureFrame()?.asTuple },
            maxFps: picture.displayMaxFps,
            streamFps: chrome.streamFps,
            pacingMode: picture.quickSettings.pacingMode,
            isActive: true
        )
        .ignoresSafeArea()
        #endif
    }

    private var focusSentinel: some View {
        Button(action: summonOverlay) {
            Color.clear.frame(width: DishSpace.s1, height: DishSpace.s1)
        }
        .buttonStyle(.plain)
        .focused($focusTarget, equals: .sentinel)
        #if os(tvOS)
        .onExitCommand(perform: summonOverlay)
        #endif
        .accessibilityLabel(Text(words.showOverlayControls))
        .accessibilityIdentifier("play.focusSentinel")
    }

    private func telemetryOverlay(pcId: String, picture: ActivePictureFacts, overlayVisible: Bool) -> some View {
        VStack {
            HStack {
                TVTelemetryHudView(
                    pcId: pcId,
                    mode: picture.telemetryHudMode,
                    audioState: picture.audioState,
                    overlayVisible: overlayVisible
                )
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .tvOverscanSafeArea()
    }

    @ViewBuilder
    private func submenuOverlay(
        _ submenu: PlayOverlaySubmenu,
        chrome: TVPlayCoverChromeState,
        picture: ActivePictureFacts,
        overlay: PlayOverlayFacts
    ) -> some View {
        if submenu == .keyboard {
            keyboardEntryOverlay
        } else {
            HStack {
                Spacer(minLength: 0)
                activeDrawerContent(submenu, chrome: chrome, picture: picture, overlay: overlay)
            }
            .tvOverscanSafeArea()
        }
    }

    @ViewBuilder
    private func activeDrawerContent(
        _ submenu: PlayOverlaySubmenu,
        chrome: TVPlayCoverChromeState,
        picture: ActivePictureFacts,
        overlay: PlayOverlayFacts
    ) -> some View {
        switch submenu {
        case .quickSettings:
            quickSettingsDrawer(chrome: chrome, picture: picture, overlay: overlay)
        case .audioStream:
            audioStreamDrawer(chrome: chrome, picture: picture, overlay: overlay)
        case .destination:
            destinationDrawer(pcId: chrome.pcId, destination: overlay.destination)
        case .roster:
            rosterDrawer(pcId: chrome.pcId, facts: overlay.multiStreamFacts)
        case .controls, .switchApp, .keyboard, .arrange:
            EmptyView()
        }
    }

    private func audioStreamDrawer(
        chrome: TVPlayCoverChromeState,
        picture: ActivePictureFacts,
        overlay: PlayOverlayFacts
    ) -> some View {
        let pcId = chrome.pcId
        return TVAudioStreamDrawer(
            pcId: pcId,
            facts: overlay.audioStreamFacts,
            currentSettings: picture.quickSettings,
            hasLiveAudioOverrides: overlay.hasLiveAudioOverrides,
            canSaveForGame: chrome.canSaveForGame,
            onSetLocalMuted: { playStore.performScreen(.setLocalAudioMuted($0), on: pcId) },
            onSetRoute: { playStore.performScreen(.setAudioRoute($0), on: pcId) },
            onSetAudioSource: { playStore.performScreen(.setAudioSource($0), on: pcId) },
            onUpdateSettings: { playStore.performQuickSettings(.update($0)) },
            onSaveForGame: { playStore.performQuickSettings(.saveAudioForCurrentGame) },
            onSaveForPc: { playStore.performQuickSettings(.saveAudioForCurrentPc) },
            onResetAudio: { playStore.performQuickSettings(.resetAudio) },
            onDismiss: popTopOverlayLayer
        )
    }

    private func destinationDrawer(pcId: String, destination: PlayDestinationFacts) -> some View {
        TVPlayDestinationDrawer(
            pcId: pcId,
            destination: destination,
            onSelectTarget: { playStore.performScreen(.setVideoTarget($0), on: pcId) },
            onClose: popTopOverlayLayer
        )
        #if os(tvOS)
        .onExitCommand(perform: popTopOverlayLayer)
        #endif
        .onAppear { playStore.performScreen(.startTargetsPolling, on: pcId) }
        .onDisappear { playStore.performScreen(.stopTargetsPolling, on: pcId) }
    }

    private func rosterDrawer(pcId: String, facts: MultiStreamFacts) -> some View {
        TVStreamRosterDrawer(
            pcId: pcId,
            facts: facts,
            onSwitchDisplay: { playStore.performMultiStream(.switchMultiStreamDisplay($0), on: pcId) },
            onUpdatePolicy: { playStore.performMultiStream(.updateStreamInputPolicy($1, streamId: $0), on: pcId) },
            onKickViewer: { playStore.performMultiStream(.stopPeerStream($0), on: pcId) },
            onTogglePanicMute: {
                playStore.performMultiStream(.setRosterPanicMute(!facts.panicMuted), on: pcId)
            },
            onLeaveSelfStream: playStore.leavePlayCover,
            onRefreshRoster: { playStore.performMultiStream(.refreshStreamsRoster, on: pcId) },
            onClose: popTopOverlayLayer
        )
        #if os(tvOS)
        .onExitCommand(perform: popTopOverlayLayer)
        #endif
    }

    private func quickSettingsDrawer(
        chrome: TVPlayCoverChromeState,
        picture: ActivePictureFacts,
        overlay: PlayOverlayFacts
    ) -> some View {
        TVQuickSettingsDrawer(
            current: picture.quickSettings,
            display: picture.displayMetrics,
            capabilities: picture.capabilityGate,
            isMoonlight: !picture.isSatellite,
            hasLiveOverrides: overlay.hasLiveVideoOverrides,
            canSaveForGame: chrome.canSaveForGame,
            isDebouncePending: playStore.quickSettingsDebouncePending,
            onUpdate: { playStore.performQuickSettings(.update($0)) },
            onUpdateDebounced: { playStore.performQuickSettings(.updateDebounced($0)) },
            onFlushDebounced: { playStore.performQuickSettings(.flushDebounced) },
            onCancelDebounced: { playStore.performQuickSettings(.cancelDebounced) },
            onReset: { playStore.performQuickSettings(.resetVideo) },
            onSaveForGame: { playStore.performQuickSettings(.saveVideoForCurrentGame) },
            onSaveForPc: { playStore.performQuickSettings(.saveVideoForCurrentPc) },
            onRequestDiscardConfirm: requestQuickSettingsDiscardConfirm,
            onDismiss: { playStore.performOverlay(.closeSubmenu(.quickSettings)) }
        )
    }

    private var keyboardEntryOverlay: some View {
        VStack(spacing: DishSpace.s6) {
            Text(words.keyboardLabel)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            HStack(spacing: DishSpace.s3) {
                specialKeyControl("Esc", usage: 0x29)
                specialKeyControl("Tab", usage: 0x2B)
                specialKeyControl("Bksp", usage: 0x2A)
                specialKeyControl("Enter", usage: 0x28)
                specialKeyControl("Win", usage: 0xE3)
                actionKeyControl("Alt+Tab", action: router.sendAltTab)
            }
            TextField(words.keyboardLabel, text: $keyboardDraft)
                .onSubmit(submitKeyboardText)
                .frame(maxWidth: DishSize.sheetMaxWidth)
            HStack(spacing: DishSpace.s6) {
                Button(words.done, action: submitKeyboardText)
                    .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                Button(words.cancel, action: popTopOverlayLayer)
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            }
        }
        .padding(DishSpace.s12)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        #if os(tvOS)
        .onExitCommand(perform: popTopOverlayLayer)
        #endif
    }

    private func specialKeyControl(_ label: String, usage: UInt16) -> some View {
        Button(label) { router.sendSpecialKey(usage: usage) }
            .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
    }

    private func actionKeyControl(_ label: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
    }
}

private extension TVPlayCover {
    func handleAppear(chromeOpen: Bool) {
        focusTarget = .sentinel
        playStore.performDesktopInput(.setVirtualMouseKeyboardHandler { [weak playStore] in
            playStore?.performOverlay(.openSubmenu(.keyboard, from: .keyboard))
        })
        playStore.performDesktopInput(.startHardware)
        playStore.performDesktopInput(.setHardwareOverlayVisible(chromeOpen))
        playStore.performDesktopInput(.setTvOverlayOrShellFocused(chromeOpen))
    }

    func handleDisappear() {
        playStore.performDesktopInput(.setVirtualMouseKeyboardHandler(nil))
        playStore.performOverlay(.setHold(.modeSwitch, active: false))
        playStore.performDesktopInput(.setTvOverlayOrShellFocused(true))
        playStore.performDesktopInput(.stopHardware)
    }

    func syncChromeOwnership(_ key: TVChromeOwnershipKey) {
        playStore.performDesktopInput(.setHardwareOverlayVisible(key.chromeOpen))
        playStore.performDesktopInput(.setTvOverlayOrShellFocused(key.chromeOpen))
        if !key.chromeOpen {
            focusTarget = .sentinel
        } else if key.shouldFocusBanner {
            focusTarget = .banner
        }
    }

    func handleMenuPress() {
        playStore.performOverlay(.popBack(summonWhenEmpty: true))
    }

    func popTopOverlayLayer() {
        playStore.performOverlay(.popBack(summonWhenEmpty: false))
    }

    func summonOverlay() {
        playStore.performOverlay(.summon(initialFocus: .leaveStream))
    }

    func requestQuickSettingsDiscardConfirm(
        apply: @escaping @MainActor () -> Void,
        discard: @escaping @MainActor () -> Void
    ) {
        pendingQuickSettingsDiscard = TVPendingDiscardActions(apply: apply, discard: discard)
        playStore.performOverlay(.openConfirmation(.discardPendingChanges))
    }

    func applyPendingQuickSettingsAndDismiss() {
        let pending = pendingQuickSettingsDiscard
        pendingQuickSettingsDiscard = nil
        playStore.performOverlay(.dismissConfirmation)
        pending?.apply()
    }

    func discardPendingQuickSettingsAndDismiss() {
        let pending = pendingQuickSettingsDiscard
        pendingQuickSettingsDiscard = nil
        playStore.performOverlay(.dismissConfirmation)
        pending?.discard()
    }

    func clearPendingQuickSettingsDiscard() {
        pendingQuickSettingsDiscard = nil
    }

    func confirmPresentedBinding(_ confirm: PlayOverlayConfirmation?) -> Binding<Bool> {
        Binding(
            get: { confirm != nil },
            set: { presented in
                if !presented {
                    playStore.performOverlay(.dismissConfirmation)
                }
            }
        )
    }

    @ViewBuilder
    func confirmDialogButtons(_ confirm: PlayOverlayConfirmation?) -> some View {
        switch confirm {
        case let .closeApp(appId, _):
            Button(words.closeAppAction, role: .destructive) {
                playStore.closeActivePictureApp(appId)
            }
            Button(words.cancel, role: .cancel) {}
        case let .forceCloseApp(appId, _):
            Button(words.forceCloseAction, role: .destructive) {
                playStore.forceCloseActivePictureApp(appId)
            }
            Button(words.cancel, role: .cancel) {}
        case .discardPendingChanges:
            Button(words.applyChangesAction, action: applyPendingQuickSettingsAndDismiss)
            Button(words.discardChangesAction, role: .destructive, action: discardPendingQuickSettingsAndDismiss)
            Button(words.cancel, role: .cancel, action: clearPendingQuickSettingsDiscard)
        case nil:
            Button(words.cancel, role: .cancel) {}
        }
    }

    func sendPointerRel(_ dx: Int16, _ dy: Int16, _ buttons: UInt8, _ scrollV: Int16, _ scrollH: Int16) {
        playStore.performDesktopInput(.pointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: scrollV, scrollH: scrollH))
    }

    func submitKeyboardText() {
        if !keyboardDraft.isEmpty {
            playStore.performDesktopInput(.text(keyboardDraft))
            keyboardDraft = ""
        }
        popTopOverlayLayer()
    }

    func currentFormatDescription() -> (format: CMVideoFormatDescription, refreshHz: Int, isHdr10: Bool)? {
        guard let format = playStore.activeVideoFormatBox()?.formatDescription,
              let signal = playStore.activePictureDisplaySignal() else { return nil }
        return (format: format, refreshHz: signal.refreshHz, isHdr10: signal.isHdr10)
    }
}
