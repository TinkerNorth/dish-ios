// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// D-96 + D-105..D-112 2-row floating Command Overlay over live PC video:
/// - Top bar: `<App> · <PC>`, Input Policy badge, `N viewers` roster pill,
///   sound warning badge, and dismiss `×`.
/// - Row 1 (Controls & Input): `Controls` popover (5 modes + Customize),
///   always-visible `Keyboard`, `Game`/`Desktop` mode, `Audio stream`
///   (`play.overlay.sound`, zero duplicate Row 2 Mute button!), `Video stream`,
///   `Move screen to…`, `Switch app`.
/// - Row 2 (Session & Telemetry): `Resume`, `Leave stream`, `Close app`, `Telemetry`.
/// - All sub-sheets, popovers, and close confirmations are driven strictly by
///   `PlayOverlayStack` (`NAV-IOS-1`, `NAV-IOS-4`) so hardware Escape pops only
///   the top layer back to the command bar.
struct PictureCommandOverlay: View {
    let state: PictureOverlayState
    let actions: PlayActions

    @Environment(\.scenePhase) private var scenePhase
    @State private var holdState = PlayOverlayHoldState()
    @FocusState private var focusedControl: PlayOverlayControlID?

    private var activeSubmenu: PlayOverlaySubmenu? {
        state.playOverlayStack.activeSubmenu
    }

    private var activeCloseConfirm: CloseAppConfirmState? {
        guard case .closeApp = state.playOverlayStack.activeConfirmation else { return nil }
        return state.closeAppConfirm
    }

    var body: some View {
        ZStack {
            scrimLayer
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomTwoRowDock
            }
            .padding(.horizontal, DishSpace.page)
            .padding(.vertical, DishSpace.s4)
        }
        .modifier(CloseAppDialog(state: closeAppBinding, confirm: actions.closePictureApp))
        .sheet(isPresented: submenuBinding(.quickSettings)) {
            StreamQuickSettingsSheet(
                state: state.quickSettings,
                update: actions.updateQuickSettings,
                reset: actions.overlaySheets.resetVideoQuickSettings,
                dismiss: { actions.overlaySheets.closeSubmenu(.quickSettings) },
                saveForGame: actions.overlaySheets.saveVideoForGame,
                saveForPc: actions.overlaySheets.saveVideoForPc
            )
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: submenuBinding(.audioStream)) {
            PlayAudioStreamSheet(
                pcId: state.pcId,
                facts: state.audioStreamFacts,
                state: state.audioStreamSheet,
                onSetLocalMuted: actions.overlaySheets.setLocalAudioMuted,
                onSetRoute: actions.overlaySheets.setAudioStreamRoute,
                onSetAudioSource: actions.overlaySheets.setAudioStreamSource,
                onUpdateSettings: actions.updateQuickSettings,
                onSaveForGame: actions.overlaySheets.saveAudioForGame,
                onSaveForPc: actions.overlaySheets.saveAudioForPc,
                onReset: actions.overlaySheets.resetAudioQuickSettings,
                onDismiss: { actions.overlaySheets.closeSubmenu(.audioStream) }
            )
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: submenuBinding(.destination)) {
            PlayDestinationSheetBody(
                state: state.destinationSheet,
                selectTarget: selectDestinationTarget,
                pullHere: pullDestinationHere,
                stopTv: stopDestinationTv,
                dismiss: { actions.overlaySheets.closeSubmenu(.destination) }
            )
            .preferredColorScheme(.dark)
            .onAppear(perform: actions.overlaySheets.startTargetsPolling)
            .onDisappear(perform: actions.overlaySheets.stopTargetsPolling)
        }
        .sheet(isPresented: submenuBinding(.roster)) {
            rosterSheetContent
                .preferredColorScheme(.dark)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.commandOverlay")
        .onChange(of: focusedControl) { _, next in
            holdState.setFocusedControl(next)
        }
        .onChange(of: holdState.hoverHeld) { _, active in
            actions.setOverlayHold(.hover, active)
        }
        .onChange(of: holdState.keyboardFocusHeld) { _, active in
            actions.setOverlayHold(.keyboardFocus, active)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                releaseOverlayHolds()
            }
        }
        .onDisappear(perform: releaseOverlayHolds)
    }

    private func releaseOverlayHolds() {
        holdState.clearAll()
        actions.setOverlayHold(.hover, false)
        actions.setOverlayHold(.keyboardFocus, false)
    }

    private var rosterSheetContent: some View {
        StreamRosterSheet(
            state: state.rosterSheet,
            switchDisplay: actions.overlaySheets.switchMultiStreamDisplay,
            updatePolicy: actions.overlaySheets.updateStreamInputPolicy,
            kickViewer: actions.overlaySheets.kickPeerStream,
            togglePanicMute: { actions.overlaySheets.setRosterPanicMute(!state.rosterPanicMuted) },
            leaveSelfStream: leaveSelfFromRoster,
            onRefresh: actions.overlaySheets.refreshStreamsRoster,
            isLiveOverlay: true,
            dismiss: { actions.overlaySheets.closeSubmenu(.roster) }
        )
    }

    private func submenuBinding(_ target: PlayOverlaySubmenu) -> Binding<Bool> {
        Binding(
            get: { activeSubmenu == target },
            set: { presented in
                if !presented {
                    actions.overlaySheets.closeSubmenu(target)
                }
            }
        )
    }

    private var closeAppBinding: Binding<CloseAppConfirmState?> {
        Binding(
            get: { activeCloseConfirm },
            set: { next in
                if next == nil {
                    actions.overlaySheets.dismissConfirmation()
                }
            }
        )
    }

    private func leaveSelfFromRoster() {
        actions.overlaySheets.closeSubmenu(.roster)
        actions.stop()
    }

    private func selectDestinationTarget(_ target: String) {
        actions.overlaySheets.selectVideoTarget(target)
        actions.overlaySheets.closeSubmenu(.destination)
    }

    private func pullDestinationHere() {
        actions.overlaySheets.pullScreenHere()
        actions.overlaySheets.closeSubmenu(.destination)
    }

    private func stopDestinationTv() {
        actions.overlaySheets.stopStreamingOnTv()
        actions.overlaySheets.closeSubmenu(.destination)
    }
}

private extension PictureCommandOverlay {
    var scrimLayer: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [DishTheme.overlayScrim, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: DishSize.overlayScrimHeight)
            Spacer(minLength: 0)
            LinearGradient(
                colors: [.clear, DishTheme.overlayScrim],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: DishSize.overlayScrimHeight)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    var topBar: some View {
        HStack(spacing: DishSpace.s3) {
            Text(state.title)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
                .lineLimit(1)
                .accessibilityIdentifier("play.overlay.title")
            if let policyTitle = state.inputPolicyBadgeTitle {
                Chip(text: policyTitle, tone: state.inputPolicyBadgeTone)
            }
            if let viewersTitle = state.viewersBadgeTitle {
                Button(action: openRosterSheet) {
                    Label(viewersTitle, systemImage: DishSymbol.viewers)
                }
                .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceFloating, ink: DishTheme.onSurface))
                .focused($focusedControl, equals: .viewers)
                .accessibilityIdentifier("play.overlay.viewers")
            }
            if let soundBadge = state.topSoundBadge {
                Button(action: openAudioSheet) {
                    Label(soundBadge.title, systemImage: soundBadge.symbol)
                }
                .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.warningFill, ink: DishTheme.warning))
                .focused($focusedControl, equals: .soundBadge)
                .accessibilityIdentifier("play.overlay.soundBadge")
            }
            Spacer(minLength: DishSpace.s4)
            Button(action: actions.dismissOverlay) {
                Image(systemName: DishSymbol.close)
                    .font(DishFont.headline)
                    .foregroundStyle(DishTheme.onSurface)
                    .frame(width: DishSize.padRound, height: DishSize.padRound)
                    .background(Circle().fill(DishTheme.surfaceFloating))
                    .overlay(Circle().strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke))
            }
            .buttonStyle(.round)
            .focused($focusedControl, equals: .dismiss)
            .accessibilityLabel(Text(state.dismissTitle))
            .accessibilityIdentifier("play.overlay.dismiss")
        }
        .onHover { holdState.setTopBarHovered($0) }
    }

    var bottomTwoRowDock: some View {
        VStack(spacing: DishSpace.s2) {
            controlsRow
            sessionRow
        }
        .padding(.horizontal, DishSpace.s4)
        .padding(.vertical, DishSpace.s3)
        .background(
            RoundedRectangle(cornerRadius: DishSize.floatingCorner, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.floatingCorner, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
        )
        .shadow(
            color: DishTheme.floatingShadow.color,
            radius: DishTheme.floatingShadow.radius,
            x: DishTheme.floatingShadow.x,
            y: DishTheme.floatingShadow.y
        )
        .frame(maxWidth: DishSize.floatingBarMaxWidth)
        .onHover { holdState.setDockHovered($0) }
    }

    var controlsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s2) {
                controlsMenu
                keyboardButton
                inputModeButton
                audioStreamButton
                qualityButton
                if let moveTitle = state.moveScreenTitle {
                    Button(action: openDestinationSheet) {
                        Label(moveTitle, systemImage: DishSymbol.moveScreen)
                    }
                    .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
                    .focused($focusedControl, equals: .moveScreen)
                    .accessibilityIdentifier("play.overlay.moveScreen")
                }
                if !state.switchableApps.isEmpty {
                    switchAppButton
                }
            }
        }
        .onScrollPhaseChange { _, phase in
            if phase != .idle {
                actions.noteOverlayInteraction()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    var sessionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s2) {
                resumeButton
                leaveStreamButton
                if let closeConfirm = state.closeAppConfirm {
                    closeAppButton(closeConfirm)
                }
                telemetryButton
            }
        }
        .onScrollPhaseChange { _, phase in
            if phase != .idle {
                actions.noteOverlayInteraction()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    var resumeButton: some View {
        Button(action: actions.dismissOverlay) {
            Label(state.resumeTitle, systemImage: DishSymbol.resume)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.primary, ink: DishTheme.onPrimary))
        .focused($focusedControl, equals: .resume)
        .accessibilityIdentifier("play.overlay.resume")
    }

    var leaveStreamButton: some View {
        Button(action: actions.stop) {
            Label(state.leaveStreamTitle, systemImage: DishSymbol.leaveStream)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .focused($focusedControl, equals: .leaveStream)
        .accessibilityHint(Text(state.leaveStreamHint))
        .accessibilityIdentifier("play.overlay.leaveStream")
    }

    func closeAppButton(_ confirm: CloseAppConfirmState) -> some View {
        Button { openCloseAppDialog(confirm) } label: {
            Label(confirm.confirm, systemImage: DishSymbol.closeApp)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.errorDim, ink: DishTheme.error))
        .focused($focusedControl, equals: .closeApp)
        .accessibilityHint(Text(state.closeAppHint))
        .accessibilityIdentifier("play.overlay.closeApp")
    }

    var telemetryButton: some View {
        Button(action: toggleTelemetry) {
            Label(state.telemetryTitle, systemImage: DishSymbol.telemetry)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: state.telemetryFill, ink: state.telemetryInk))
        .focused($focusedControl, equals: .telemetry)
        .accessibilityAddTraits(state.telemetryOn ? .isSelected : [])
        .accessibilityIdentifier("play.overlay.telemetry")
    }

    var audioStreamButton: some View {
        Button(action: openAudioSheet) {
            Label(state.audioStreamTitle, systemImage: DishSymbol.audioStream)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: state.soundFill, ink: state.soundInk))
        .disabled(state.soundDisabled)
        .focused($focusedControl, equals: .sound)
        .accessibilityIdentifier("play.overlay.sound")
    }

    var controlsMenu: some View {
        Button(action: openControlsPopover) {
            Label(state.controlsTitle, systemImage: DishSymbol.controls)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .focused($focusedControl, equals: .controls)
        .popover(isPresented: submenuBinding(.controls)) {
            PictureControlsPopover(
                modes: state.controlModes,
                customizeTitle: state.customizeTitle,
                selectMode: selectControlMode,
                openArrange: openArrangeFromOverlay
            )
            .preferredColorScheme(.dark)
            .presentationCompactAdaptation(.popover)
        }
        .accessibilityIdentifier("play.overlay.controls")
    }

    var inputModeButton: some View {
        Button(action: toggleInputMode) {
            Label(state.inputModeTitle, systemImage: state.inputModeSymbol)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: state.inputModeFill, ink: state.inputModeInk))
        .focused($focusedControl, equals: .inputMode)
        .accessibilityIdentifier("play.overlay.inputMode")
    }

    var keyboardButton: some View {
        Button(action: openKeyboardFromOverlay) {
            Label(state.keyboardTitle, systemImage: DishSymbol.keyboard)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .focused($focusedControl, equals: .keyboard)
        .accessibilityIdentifier("play.overlay.keyboard")
    }

    var qualityButton: some View {
        Button(action: openQualitySheet) {
            Label(state.qualityTitle, systemImage: DishSymbol.quality)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .focused($focusedControl, equals: .quickSettings)
        .accessibilityIdentifier("play.overlay.quality")
    }

    var switchAppButton: some View {
        Button(action: openSwitchAppPopover) {
            Label(state.switchAppTitle, systemImage: DishSymbol.switchApp)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .focused($focusedControl, equals: .switchApp)
        .popover(isPresented: submenuBinding(.switchApp)) {
            SwitchAppPopover(apps: state.switchableApps, selectApp: selectSwitchApp)
                .preferredColorScheme(.dark)
                .presentationCompactAdaptation(.popover)
        }
        .accessibilityIdentifier("play.overlay.switchApp")
    }

    func toggleTelemetry() {
        actions.noteOverlayInteraction()
        actions.toggleTelemetryHud()
    }

    func toggleInputMode() {
        actions.noteOverlayInteraction()
        actions.toggleInputMode()
    }

    func openControlsPopover() {
        actions.overlaySheets.openSubmenu(.controls, .controls)
    }

    func openAudioSheet() {
        actions.overlaySheets.openSubmenu(.audioStream, .sound)
    }

    func openQualitySheet() {
        actions.overlaySheets.openSubmenu(.quickSettings, .quickSettings)
    }

    func openDestinationSheet() {
        actions.overlaySheets.openSubmenu(.destination, .moveScreen)
    }

    func openSwitchAppPopover() {
        actions.overlaySheets.openSubmenu(.switchApp, .switchApp)
    }

    func openRosterSheet() {
        actions.overlaySheets.openSubmenu(.roster, .viewers)
    }

    func openCloseAppDialog(_ confirm: CloseAppConfirmState) {
        actions.overlaySheets.openConfirmation(.closeApp(appId: confirm.id, appName: confirm.title))
    }

    func selectControlMode(_ mode: PlayControlMode) {
        actions.dismissOverlay()
        actions.selectControlMode(mode)
    }

    func openArrangeFromOverlay() {
        actions.overlaySheets.closeSubmenu(.controls)
        actions.overlaySheets.openSubmenu(.arrange, .controls)
    }

    func openKeyboardFromOverlay() {
        actions.dismissOverlay()
        actions.overlaySheets.openSubmenu(.keyboard, .keyboard)
    }

    func selectSwitchApp(_ appId: String) {
        actions.dismissOverlay()
        actions.switchPictureApp(appId)
    }
}
