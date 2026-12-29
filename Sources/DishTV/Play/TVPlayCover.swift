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
    @Environment(AppModel.self) private var model

    @FocusState private var focusTarget: TVPlayFocusTarget?
    @State private var modeSwitchActive = false
    @State private var keyboardDraft = ""
    @State private var pendingQuickSettingsDiscard: TVPendingDiscardActions?

    private let words = L10n.app

    package init() {}

    package var body: some View {
        let screenPlay = model.screenPlayFacts
        let stack = screenPlay.picturePlayOverlayStack
        let banner = tvPlayStatusBanner(screenPlay: screenPlay, words: words)
        let bannerActionable = banner?.isActionable == true
        let activeSubmenu = stack.activeSubmenu
        let activeConfirm = stack.activeConfirmation
        let drawerOrDialogOpen = activeSubmenu != nil || activeConfirm != nil
        let interactiveChrome = drawerOrDialogOpen || bannerActionable
        let chromeKey = TVChromeOwnershipKey(
            overlayVisible: screenPlay.pictureOverlayVisible,
            interactiveChrome: interactiveChrome,
            bannerActionable: bannerActionable
        )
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
                    onForceClose: { openForceCloseConfirm(screenPlay) },
                    onApplyFix: model.applyActivePictureDiagnosticFix,
                    onDismiss: model.dismissActiveStillRunningNotice
                )
                .focused($focusTarget, equals: .banner)
                #if os(tvOS)
                .onExitCommand(perform: popTopOverlayLayer)
                #endif
            }
            if screenPlay.pictureOverlayVisible {
                TVCommandOverlay(
                    screenPlay: screenPlay,
                    returnFocus: stack.returnFocus,
                    showSwitchAppStrip: activeSubmenu == .switchApp,
                    isSubmenuOpen: activeSubmenu != nil && activeSubmenu != .switchApp,
                    actions: overlayActions
                )
                #if os(tvOS)
                .onExitCommand(perform: popTopOverlayLayer)
                #endif
            }
            if let submenu = activeSubmenu, submenu != .switchApp {
                submenuOverlay(submenu, screenPlay: screenPlay)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { handleAppear(chromeOpen: chromeKey.chromeOpen) }
        .onDisappear(perform: handleDisappear)
        .onChange(of: chromeKey, initial: true) { _, key in
            syncChromeOwnership(key)
        }
        .onChange(of: modeSwitchActive) { _, switching in
            model.setPlayOverlayHold(.modeSwitch, active: switching)
        }
        .confirmationDialog(
            tvConfirmDialogTitle(activeConfirm, screenPlay: screenPlay, words: words),
            isPresented: confirmPresentedBinding(activeConfirm),
            titleVisibility: .visible
        ) {
            confirmDialogButtons(activeConfirm)
        } message: {
            Text(tvConfirmDialogMessage(activeConfirm, screenPlay: screenPlay, words: words))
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
            streamFps: screenPlay.pictureQuickSettings.frameRate.fps ?? screenPlay.displayMaxFps,
            pacingMode: screenPlay.pictureQuickSettings.pacingMode,
            overlayVisible: screenPlay.pictureOverlayVisible,
            drawerOrDialogOpen: drawerOrDialogOpen,
            inputMode: screenPlay.pictureSessionInputMode,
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
            frameSource: model.activePictureFrameSource(),
            takeLatestFrame: model.takeLatestPictureFrameWithHdr,
            maxFps: screenPlay.displayMaxFps,
            streamFps: screenPlay.pictureQuickSettings.frameRate.fps ?? screenPlay.displayMaxFps,
            pacingMode: screenPlay.pictureQuickSettings.pacingMode,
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
    private func submenuOverlay(_ submenu: PlayOverlaySubmenu, screenPlay: ScreenPlayFacts) -> some View {
        if submenu == .keyboard {
            keyboardEntryOverlay
        } else {
            let pcId = screenPlay.activePicturePcId ?? ""
            HStack {
                Spacer(minLength: 0)
                activeDrawerContent(submenu, pcId: pcId, screenPlay: screenPlay)
            }
            .tvOverscanSafeArea()
        }
    }

    @ViewBuilder
    private func activeDrawerContent(_ submenu: PlayOverlaySubmenu, pcId: String, screenPlay: ScreenPlayFacts) -> some View {
        switch submenu {
        case .quickSettings:
            quickSettingsDrawer(screenPlay: screenPlay)
        case .audioStream:
            audioStreamDrawer(pcId: pcId, screenPlay: screenPlay)
        case .destination:
            destinationDrawer(pcId: pcId, screenPlay: screenPlay)
        case .roster:
            rosterDrawer(pcId: pcId, screenPlay: screenPlay)
        case .controls, .switchApp, .keyboard, .arrange:
            EmptyView()
        }
    }

    private func audioStreamDrawer(pcId: String, screenPlay: ScreenPlayFacts) -> some View {
        TVAudioStreamDrawer(
            pcId: pcId,
            facts: screenPlay.pictureAudioStreamFacts,
            currentSettings: screenPlay.pictureQuickSettings,
            hasLiveAudioOverrides: screenPlay.pictureHasLiveAudioOverrides,
            canSaveForGame: !screenPlay.pictureAppIsDesktop && screenPlay.pictureAppId != nil,
            onSetLocalMuted: { model.setLocalAudioMuted($0, for: pcId) },
            onSetRoute: { model.setAudioStreamRoute($0, for: pcId) },
            onSetAudioSource: { model.setAudioStreamSource($0, for: pcId) },
            onUpdateSettings: model.updateActivePictureQuickSettings,
            onSaveForGame: model.saveActiveAudioSettingsForCurrentGame,
            onSaveForPc: model.saveActiveAudioSettingsForCurrentPc,
            onResetAudio: model.resetActiveAudioQuickSettings,
            onDismiss: popTopOverlayLayer
        )
    }

    private func destinationDrawer(pcId: String, screenPlay: ScreenPlayFacts) -> some View {
        TVPlayDestinationDrawer(
            pcId: pcId,
            fact: screenPlay.pcs.first { $0.id == pcId },
            onSelectTarget: { model.setScreenVideoTarget($0, on: pcId) },
            onClose: popTopOverlayLayer
        )
        #if os(tvOS)
        .onExitCommand(perform: popTopOverlayLayer)
        #endif
        .onAppear { model.startScreenTargetsPolling(for: pcId) }
        .onDisappear { model.stopScreenTargetsPolling(for: pcId) }
    }

    private func rosterDrawer(pcId: String, screenPlay: ScreenPlayFacts) -> some View {
        TVStreamRosterDrawer(
            pcId: pcId,
            facts: screenPlay.pictureMultiStreamFacts,
            onSwitchDisplay: { model.switchMultiStreamDisplay($0, on: pcId) },
            onUpdatePolicy: { streamId, policy in model.updateStreamInputPolicy(policy, streamId: streamId, on: pcId) },
            onKickViewer: { model.stopPeerStream($0, on: pcId) },
            onTogglePanicMute: { model.setRosterPanicMute(!screenPlay.pictureMultiStreamFacts.panicMuted, on: pcId) },
            onLeaveSelfStream: model.leavePlayCover,
            onRefreshRoster: { model.refreshStreamsRoster(for: pcId) },
            onClose: popTopOverlayLayer
        )
        #if os(tvOS)
        .onExitCommand(perform: popTopOverlayLayer)
        #endif
    }

    private func quickSettingsDrawer(screenPlay: ScreenPlayFacts) -> some View {
        TVQuickSettingsDrawer(
            current: screenPlay.pictureQuickSettings,
            display: screenPlay.displayMetrics,
            capabilities: screenPlay.pictureCapabilityGate,
            isMoonlight: !screenPlay.pictureIsSatellite,
            hasLiveOverrides: screenPlay.pictureHasLiveVideoOverrides,
            canSaveForGame: !screenPlay.pictureAppIsDesktop && screenPlay.pictureAppId != nil,
            onUpdate: model.updateActivePictureQuickSettings,
            onReset: model.resetActiveVideoQuickSettings,
            onSaveForGame: model.saveActiveVideoSettingsForCurrentGame,
            onSaveForPc: model.saveActiveVideoSettingsForCurrentPc,
            onRequestDiscardConfirm: requestQuickSettingsDiscardConfirm,
            onDismiss: { model.closePlayOverlaySubmenu(.quickSettings) }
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
        model.sendDesktopKeyboard(down: true, hidUsage: 0xE2, modifiers: HidToWin32Vk.modifierAlt)
        model.sendDesktopKeyboard(down: true, hidUsage: 0x2B, modifiers: HidToWin32Vk.modifierAlt)
        model.sendDesktopKeyboard(down: false, hidUsage: 0x2B, modifiers: HidToWin32Vk.modifierAlt)
        model.sendDesktopKeyboard(down: false, hidUsage: 0xE2, modifiers: 0)
    }

    var overlayActions: TVOverlayActions {
        TVOverlayActions(
            resume: model.dismissPictureOverlay,
            leaveStream: model.leavePlayCover,
            requestCloseApp: { appId in
                let name = model.screenPlayFacts.pictureAppName ?? appId
                model.openPlayOverlayConfirmation(.closeApp(appId: appId, appName: name))
            },
            requestForceCloseApp: { appId in
                let name = model.screenPlayFacts.pictureStillRunningAppName ?? model.screenPlayFacts.pictureAppName ?? appId
                model.openPlayOverlayConfirmation(.forceCloseApp(appId: appId, appName: name))
            },
            toggleInputMode: toggleInputMode,
            openKeyboard: { model.openPlayOverlaySubmenu(.keyboard, from: .keyboard) },
            toggleSwitchApp: toggleSwitchAppStrip,
            switchApp: selectSwitchApp,
            openAudioDrawer: { model.openPlayOverlaySubmenu(.audioStream, from: .sound) },
            openDestinationDrawer: { model.openPlayOverlaySubmenu(.destination, from: .moveScreen) },
            openRosterDrawer: { model.openPlayOverlaySubmenu(.roster, from: .viewers) },
            cycleTelemetry: model.cyclePictureTelemetryHudMode,
            openQuickSettings: { model.openPlayOverlaySubmenu(.quickSettings, from: .quickSettings) },
            noteInteraction: model.notePictureOverlayInteraction
        )
    }

    func handleAppear(chromeOpen: Bool) {
        focusTarget = .sentinel
        model.setDesktopVirtualMouseKeyboardHandler { [weak model] in
            model?.openPlayOverlaySubmenu(.keyboard, from: .keyboard)
        }
        model.startHardwareKeyboardMouse()
        model.setHardwareOverlayVisible(chromeOpen)
        model.setTvOverlayOrShellFocused(chromeOpen)
    }

    func handleDisappear() {
        model.setDesktopVirtualMouseKeyboardHandler(nil)
        model.setPlayOverlayHold(.modeSwitch, active: false)
        model.setTvOverlayOrShellFocused(true)
        model.stopHardwareKeyboardMouse()
    }

    func syncChromeOwnership(_ key: TVChromeOwnershipKey) {
        model.setHardwareOverlayVisible(key.chromeOpen)
        model.setTvOverlayOrShellFocused(key.chromeOpen)
        if !key.chromeOpen {
            focusTarget = .sentinel
        } else if key.shouldFocusBanner {
            focusTarget = .banner
        }
    }

    func handleMenuPress() {
        model.handlePlayOverlayBack(summonWhenEmpty: true)
    }

    func popTopOverlayLayer() {
        model.handlePlayOverlayBack(summonWhenEmpty: false)
    }

    func summonOverlay() {
        model.summonPictureOverlay(initialFocus: .leaveStream)
    }

    func toggleInputMode() {
        model.toggleSessionInputMode()
    }

    func toggleSwitchAppStrip() {
        if model.screenPlayFacts.picturePlayOverlayStack.activeSubmenu == .switchApp {
            popTopOverlayLayer()
        } else {
            model.openPlayOverlaySubmenu(.switchApp, from: .switchApp)
        }
    }

    func selectSwitchApp(_ appId: String) {
        model.dismissPictureOverlay()
        model.switchActivePictureApp(appId)
    }

    func openForceCloseConfirm(_ screenPlay: ScreenPlayFacts) {
        guard let appId = tvForceCloseAppId(screenPlay) else { return }
        let name = tvForceCloseAppName(screenPlay, words: words)
        model.openPlayOverlayConfirmation(.forceCloseApp(appId: appId, appName: name))
    }

    func requestQuickSettingsDiscardConfirm(
        apply: @escaping @MainActor () -> Void,
        discard: @escaping @MainActor () -> Void
    ) {
        pendingQuickSettingsDiscard = TVPendingDiscardActions(apply: apply, discard: discard)
        model.openPlayOverlayConfirmation(.discardPendingChanges)
    }

    func applyPendingQuickSettingsAndDismiss() {
        let pending = pendingQuickSettingsDiscard
        pendingQuickSettingsDiscard = nil
        model.dismissPlayOverlayConfirmation()
        pending?.apply()
    }

    func discardPendingQuickSettingsAndDismiss() {
        let pending = pendingQuickSettingsDiscard
        pendingQuickSettingsDiscard = nil
        model.dismissPlayOverlayConfirmation()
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
                    model.dismissPlayOverlayConfirmation()
                }
            }
        )
    }

    @ViewBuilder
    func confirmDialogButtons(_ confirm: PlayOverlayConfirmation?) -> some View {
        switch confirm {
        case let .closeApp(appId, _):
            Button(words.closeAppAction, role: .destructive) {
                model.closeActivePictureApp(appId)
            }
            Button(words.cancel, role: .cancel) {}
        case let .forceCloseApp(appId, _):
            Button(words.forceCloseAction, role: .destructive) {
                model.forceCloseActivePictureApp(appId)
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
        model.sendDesktopPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: scrollV, scrollH: scrollH)
    }

    func submitKeyboardText() {
        if !keyboardDraft.isEmpty {
            model.sendDesktopText(keyboardDraft)
            keyboardDraft = ""
        }
        popTopOverlayLayer()
    }

    func currentFormatDescription() -> (format: CMVideoFormatDescription, refreshHz: Int, isHdr10: Bool)? {
        guard let format = model.activeVideoFormatDescription(),
              let signal = model.activePictureDisplaySignal() else { return nil }
        return (format: format, refreshHz: signal.refreshHz, isHdr10: signal.isHdr10)
    }
}
