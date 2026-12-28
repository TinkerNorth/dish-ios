// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Full-bleed zero-chrome-at-rest Apple TV Play Surface (`D-96`, `D-97`, `D-99`, `D-101`):
/// - Edge-to-edge Metal video over `DishTheme.pictureGround` (`#000000`) hosted
///   inside `TVPlayInputHostView` (`GCEventViewController`).
/// - Dual-layer Menu/Back guard + permanent invisible `.focusable()` focus
///   sentinel so Menu ALWAYS summons/dismisses the Command Overlay and NEVER
///   drops to Apple TV Home Screen while streaming.
/// - Trailing `380 pt` `TVQuickSettingsDrawer`, opt-in 2 Hz `TVTelemetryHudView`,
///   and priority non-blocking status + `Force close` escalation banners.
package struct TVPlayCover: View {
    @Environment(AppModel.self) private var model

    @FocusState private var sentinelFocused: Bool
    @State private var quickSettingsOpen = false
    @State private var overlayDialogOpen = false
    @State private var modeSwitchActive = false
    @State private var confirmForceClose = false
    @State private var showKeyboardEntry = false
    @State private var keyboardDraft = ""

    private let words = L10n.app

    package init() {}

    package var body: some View {
        let screenPlay = model.screenPlayFacts
        let banner = tvPlayStatusBanner(screenPlay: screenPlay, words: words)
        let bannerActionable = banner?.isActionable == true
        let drawerOrDialogOpen = quickSettingsOpen || overlayDialogOpen || confirmForceClose || showKeyboardEntry
        let interactiveChrome = drawerOrDialogOpen || bannerActionable
        ZStack {
            DishTheme.pictureGround.ignoresSafeArea()
            videoHost(screenPlay: screenPlay, drawerOrDialogOpen: interactiveChrome)
            if !screenPlay.pictureOverlayVisible, !interactiveChrome {
                focusSentinel
            }
            if let pcId = screenPlay.activePicturePcId, screenPlay.pictureTelemetryHudEnabled {
                telemetryOverlay(pcId: pcId, screenPlay: screenPlay)
            }
            if let banner {
                TVPlayBannerOverlay(
                    banner: banner,
                    onForceClose: { confirmForceClose = true },
                    onApplyFix: model.applyActivePictureDiagnosticFix,
                    onDismiss: model.dismissActiveStillRunningNotice
                )
            }
            if screenPlay.pictureOverlayVisible, !quickSettingsOpen {
                TVCommandOverlay(screenPlay: screenPlay, actions: overlayActions)
            }
            if quickSettingsOpen {
                quickSettingsOverlay(screenPlay: screenPlay)
            }
            if showKeyboardEntry {
                keyboardEntryOverlay
            }
        }
        .preferredColorScheme(.dark)
        #if os(tvOS)
        .onExitCommand(perform: handleMenuPress)
        #endif
        .onAppear(perform: handleAppear)
        .onDisappear(perform: handleDisappear)
        .onChange(of: screenPlay.pictureOverlayVisible || interactiveChrome) { _, chromeOpen in
            if !chromeOpen {
                sentinelFocused = true
            }
        }
        .onChange(of: drawerOrDialogOpen || modeSwitchActive) { _, paused in
            model.setPictureOverlayPaused(paused)
        }
        .confirmationDialog(
            words.forceCloseConfirmTitle(tvForceCloseAppName(screenPlay, words: words)),
            isPresented: $confirmForceClose,
            titleVisibility: .visible
        ) {
            if let appId = tvForceCloseAppId(screenPlay) {
                Button(words.forceCloseAction, role: .destructive) {
                    model.forceCloseActivePictureApp(appId)
                }
            }
            Button(words.cancel, role: .cancel) {}
        } message: {
            Text(words.unsavedProgressWillBeLost(tvForceCloseAppName(screenPlay, words: words)))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.pictureSurface")
    }

    private func videoHost(screenPlay: ScreenPlayFacts, drawerOrDialogOpen: Bool) -> some View {
        #if os(tvOS)
        TVPlayInputHostView(
            frameSource: model.activePictureFrameSource(),
            takeLatestFrame: model.takeLatestPictureFrameWithHdr,
            maxFps: screenPlay.displayMaxFps,
            overlayVisible: screenPlay.pictureOverlayVisible,
            drawerOrDialogOpen: drawerOrDialogOpen,
            inputMode: screenPlay.pictureSessionInputMode,
            callbacks: TVPlayHostCallbacks(
                onMenuPress: handleMenuPress,
                onSummonOverlay: summonOverlay,
                onToggleInputMode: toggleInputMode,
                onModeSwitchChanged: { modeSwitchActive = $0 },
                onPointerRel: sendPointerRel,
                onToggleKeyboard: { showKeyboardEntry.toggle() },
                takeFormatDescription: currentFormatDescription
            )
        )
        .ignoresSafeArea()
        #else
        PictureSurfaceView(
            frameSource: model.activePictureFrameSource(),
            takeLatestFrame: model.takeLatestPictureFrameWithHdr,
            maxFps: screenPlay.displayMaxFps,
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
        .focused($sentinelFocused)
        .accessibilityLabel(Text(words.showOverlayControls))
        .accessibilityIdentifier("play.focusSentinel")
    }

    private func telemetryOverlay(pcId: String, screenPlay: ScreenPlayFacts) -> some View {
        VStack {
            HStack {
                TVTelemetryHudView(
                    pcId: pcId,
                    mode: screenPlay.pictureTelemetryHudMode,
                    audioState: screenPlay.pictureAudioState,
                    overlayVisible: screenPlay.pictureOverlayVisible
                )
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .tvOverscanSafeArea()
    }

    private func quickSettingsOverlay(screenPlay: ScreenPlayFacts) -> some View {
        HStack {
            Spacer(minLength: 0)
            TVQuickSettingsDrawer(
                current: screenPlay.pictureQuickSettings,
                display: screenPlay.displayMetrics,
                capabilities: screenPlay.pictureCapabilityGate,
                hasLiveOverrides: screenPlay.pictureHasLiveSessionOverrides,
                canSaveForGame: !screenPlay.pictureAppIsDesktop && screenPlay.pictureAppId != nil,
                onUpdate: model.updateActivePictureQuickSettings,
                onReset: model.resetActivePictureQuickSettings,
                onSaveForGame: model.saveActiveSessionSettingsForCurrentGame,
                onSaveForPc: model.saveActiveSessionSettingsForCurrentPc,
                onDismiss: { quickSettingsOpen = false }
            )
        }
        .tvOverscanSafeArea()
    }

    private var keyboardEntryOverlay: some View {
        VStack(spacing: DishSpace.s6) {
            Text(words.keyboardLabel)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            TextField(words.keyboardLabel, text: $keyboardDraft)
                .onSubmit(submitKeyboardText)
                .frame(maxWidth: DishSize.sheetMaxWidth)
            HStack(spacing: DishSpace.s6) {
                Button(words.done, action: submitKeyboardText)
                    .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                Button(words.cancel) { showKeyboardEntry = false }
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            }
        }
        .padding(DishSpace.s12)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
    }

    private var overlayActions: TVOverlayActions {
        TVOverlayActions(
            resume: model.dismissPictureOverlay,
            leaveStream: model.leavePlayCover,
            closeApp: model.closeActivePictureApp,
            toggleInputMode: toggleInputMode,
            switchApp: model.switchActivePictureApp,
            toggleSound: model.togglePicturePlaySound,
            cycleTelemetry: model.cyclePictureTelemetryHudMode,
            openQuickSettings: { quickSettingsOpen = true },
            noteInteraction: model.notePictureOverlayInteraction,
            setDialogOpen: { overlayDialogOpen = $0 }
        )
    }

    private func handleAppear() {
        sentinelFocused = true
        model.startHardwareKeyboardMouse()
    }

    private func handleDisappear() {
        model.setPictureOverlayPaused(false)
        model.stopHardwareKeyboardMouse()
    }

    private func handleMenuPress() {
        let action = TVPlayInputPolicy.menuAction(
            overlayVisible: model.screenPlayFacts.pictureOverlayVisible,
            drawerOrDialogOpen: quickSettingsOpen || showKeyboardEntry
        )
        switch action {
        case .closeDrawer:
            quickSettingsOpen = false
            showKeyboardEntry = false
        case .summonOverlay:
            model.summonPictureOverlay()
        case .dismissOverlay:
            model.dismissPictureOverlay()
        }
    }

    private func summonOverlay() {
        model.summonPictureOverlay()
    }

    private func toggleInputMode() {
        model.toggleSessionInputMode()
    }

    private func sendPointerRel(_ dx: Int16, _ dy: Int16, _ buttons: UInt8, _ scrollV: Int16, _ scrollH: Int16) {
        model.sendDesktopPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: scrollV, scrollH: scrollH)
    }

    private func submitKeyboardText() {
        if !keyboardDraft.isEmpty {
            model.sendDesktopText(keyboardDraft)
            keyboardDraft = ""
        }
        showKeyboardEntry = false
    }

    private func currentFormatDescription() -> (format: CMVideoFormatDescription, refreshHz: Int, isHdr10: Bool)? {
        guard let format = model.activeVideoFormatDescription(),
              let signal = model.activePictureDisplaySignal() else { return nil }
        return (format: format, refreshHz: signal.refreshHz, isHdr10: signal.isHdr10)
    }
}
