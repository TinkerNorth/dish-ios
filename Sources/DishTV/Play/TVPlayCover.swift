// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

private enum TVActiveDrawer: Equatable {
    case quickSettings
    case audioStream
    case destination
    case roster
}

/// Full-bleed zero-chrome-at-rest Apple TV Play Surface (`D-96..D-107`).
package struct TVPlayCover: View {
    @Environment(AppModel.self) private var model

    @FocusState private var sentinelFocused: Bool
    @State private var activeDrawer: TVActiveDrawer?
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
        let drawerOrDialogOpen = activeDrawer != nil || overlayDialogOpen || confirmForceClose || showKeyboardEntry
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
            if screenPlay.pictureOverlayVisible, activeDrawer == nil {
                TVCommandOverlay(screenPlay: screenPlay, actions: overlayActions)
            }
            if let drawer = activeDrawer {
                drawerOverlay(drawer, screenPlay: screenPlay)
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

    @ViewBuilder
    private func drawerOverlay(_ drawer: TVActiveDrawer, screenPlay: ScreenPlayFacts) -> some View {
        let pcId = screenPlay.activePicturePcId ?? ""
        HStack {
            Spacer(minLength: 0)
            activeDrawerContent(drawer, pcId: pcId, screenPlay: screenPlay)
        }
        .tvOverscanSafeArea()
    }

    @ViewBuilder
    private func activeDrawerContent(_ drawer: TVActiveDrawer, pcId: String, screenPlay: ScreenPlayFacts) -> some View {
        switch drawer {
        case .quickSettings:
            quickSettingsDrawer(screenPlay: screenPlay)
        case .audioStream:
            TVAudioStreamDrawer(
                pcId: pcId,
                facts: screenPlay.pictureAudioStreamFacts,
                currentSettings: screenPlay.pictureQuickSettings,
                onSetLocalMuted: { model.setLocalAudioMuted($0, for: pcId) },
                onSetRoute: { model.setAudioStreamRoute($0, for: pcId) },
                onUpdateSettings: model.updateActivePictureQuickSettings,
                onDismiss: { activeDrawer = nil }
            )
        case .destination:
            TVPlayDestinationDrawer(
                pcId: pcId,
                fact: screenPlay.pcs.first { $0.id == pcId },
                onSelectTarget: { model.setScreenVideoTarget($0, on: pcId) },
                onClose: { activeDrawer = nil }
            )
            .onAppear { model.startScreenTargetsPolling(for: pcId) }
            .onDisappear { model.stopScreenTargetsPolling(for: pcId) }
        case .roster:
            TVStreamRosterDrawer(
                pcId: pcId,
                facts: screenPlay.pictureMultiStreamFacts,
                onSwitchDisplay: { model.switchMultiStreamDisplay($0, on: pcId) },
                onUpdatePolicy: { streamId, policy in model.updateStreamInputPolicy(policy, streamId: streamId, on: pcId) },
                onKickViewer: { model.stopPeerStream($0, on: pcId) },
                onTogglePanicMute: { model.setRosterPanicMute(!screenPlay.pictureMultiStreamFacts.panicMuted, on: pcId) },
                onClose: { activeDrawer = nil }
            )
        }
    }

    private func quickSettingsDrawer(screenPlay: ScreenPlayFacts) -> some View {
        TVQuickSettingsDrawer(
            current: screenPlay.pictureQuickSettings,
            display: screenPlay.displayMetrics,
            capabilities: screenPlay.pictureCapabilityGate,
            isMoonlight: !screenPlay.pictureIsSatellite,
            hasLiveOverrides: screenPlay.pictureHasLiveSessionOverrides,
            canSaveForGame: !screenPlay.pictureAppIsDesktop && screenPlay.pictureAppId != nil,
            onUpdate: model.updateActivePictureQuickSettings,
            onReset: model.resetActivePictureQuickSettings,
            onSaveForGame: model.saveActiveSessionSettingsForCurrentGame,
            onSaveForPc: model.saveActiveSessionSettingsForCurrentPc,
            onDismiss: { activeDrawer = nil }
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
                actionKeyControl("Alt+Tab", action: sendAltTab)
            }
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

    private func specialKeyControl(_ label: String, usage: UInt16) -> some View {
        Button(label) {
            model.sendDesktopKeyboard(down: true, hidUsage: usage)
            model.sendDesktopKeyboard(down: false, hidUsage: usage)
        }
        .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
    }

    private func actionKeyControl(_ label: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
    }
}

private extension TVPlayCover {
    func sendAltTab() {
        model.sendDesktopKeyboard(down: true, hidUsage: 0xE2, modifiers: ProtocolConstants.satModAlt)
        model.sendDesktopKeyboard(down: true, hidUsage: 0x2B, modifiers: ProtocolConstants.satModAlt)
        model.sendDesktopKeyboard(down: false, hidUsage: 0x2B, modifiers: ProtocolConstants.satModAlt)
        model.sendDesktopKeyboard(down: false, hidUsage: 0xE2, modifiers: 0)
    }

    private var overlayActions: TVOverlayActions {
        TVOverlayActions(
            resume: model.dismissPictureOverlay,
            leaveStream: model.leavePlayCover,
            closeApp: model.closeActivePictureApp,
            toggleInputMode: toggleInputMode,
            openKeyboard: { showKeyboardEntry = true },
            switchApp: model.switchActivePictureApp,
            openAudioDrawer: { activeDrawer = .audioStream },
            openDestinationDrawer: { activeDrawer = .destination },
            openRosterDrawer: { activeDrawer = .roster },
            cycleTelemetry: model.cyclePictureTelemetryHudMode,
            openQuickSettings: { activeDrawer = .quickSettings },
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
            drawerOrDialogOpen: activeDrawer != nil || showKeyboardEntry
        )
        switch action {
        case .closeDrawer:
            activeDrawer = nil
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
