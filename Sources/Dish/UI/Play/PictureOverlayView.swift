// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// D-96 + D-105..D-108 2-row floating Command Overlay over live PC video:
/// - Top bar: `<App> · <PC>`, Input Policy badge, Admin `N viewers` roster pill,
///   sound warning badge, and dismiss `×`.
/// - Row 1 (Controls & Input): `Controls` popover (5 modes + Customize),
///   always-visible `Keyboard`, `Game`/`Desktop` mode, `Audio stream`, `Quality`,
///   `Move screen`, `Switch app`.
/// - Row 2 (Session & Media): `Resume`, `Leave stream`, `Close app`,
///   `Telemetry`, and 1-tap `Sound` mute toggle.
struct PictureCommandOverlay: View {
    let state: PictureOverlayState
    let actions: PlayActions
    let openArrange: @MainActor () -> Void
    var toggleKeyboard: @MainActor () -> Void = {}

    @State private var closingApp: CloseAppConfirmState?
    @State private var controlsOpen = false
    @State private var quickSettingsOpen = false
    @State private var switchAppOpen = false
    @State private var audioSheetOpen = false
    @State private var destinationOpen = false
    @State private var rosterOpen = false

    private var anyModalOpen: Bool {
        pictureOverlayAnyModalOpenExtended(
            closingDialog: closingApp != nil,
            controlsOpen: controlsOpen,
            quickSettingsOpen: quickSettingsOpen,
            switchAppOpen: switchAppOpen,
            audioSheetOpen: audioSheetOpen,
            destinationOpen: destinationOpen,
            rosterOpen: rosterOpen
        )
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
        .onChange(of: anyModalOpen) { _, open in actions.setOverlayPaused(open) }
        .onDisappear { handleOverlayDisappear() }
        .modifier(CloseAppDialog(state: $closingApp, confirm: actions.closePictureApp))
        .sheet(isPresented: $quickSettingsOpen) {
            StreamQuickSettingsSheet(
                state: state.quickSettings,
                update: actions.updateQuickSettings,
                reset: actions.resetQuickSettings,
                dismiss: { quickSettingsOpen = false },
                saveForGame: actions.saveSessionForGame,
                saveForPc: actions.saveSessionForPc
            )
        }
        .sheet(isPresented: $audioSheetOpen) {
            PlayAudioStreamSheet(
                pcId: state.pcId,
                facts: state.audioStreamFacts,
                state: state.audioStreamSheet,
                onSetLocalMuted: actions.overlaySheets.setLocalAudioMuted,
                onSetRoute: actions.overlaySheets.setAudioStreamRoute,
                onUpdateSettings: actions.updateQuickSettings,
                onSaveForGame: actions.saveSessionForGame,
                onSaveForPc: actions.saveSessionForPc,
                onReset: actions.resetQuickSettings,
                onDismiss: { audioSheetOpen = false }
            )
        }
        .sheet(isPresented: $destinationOpen) {
            PlayDestinationSheetBody(
                state: state.destinationSheet,
                selectTarget: selectDestinationTarget,
                pullHere: pullDestinationHere,
                stopTv: stopDestinationTv,
                dismiss: { destinationOpen = false }
            )
            .onAppear(perform: actions.overlaySheets.startTargetsPolling)
            .onDisappear(perform: actions.overlaySheets.stopTargetsPolling)
        }
        .sheet(isPresented: $rosterOpen) {
            rosterSheetContent
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.commandOverlay")
    }

    private var rosterSheetContent: some View {
        StreamRosterSheet(
            state: state.rosterSheet,
            switchDisplay: actions.overlaySheets.switchMultiStreamDisplay,
            updatePolicy: actions.overlaySheets.updateStreamInputPolicy,
            kickViewer: actions.overlaySheets.kickPeerStream,
            togglePanicMute: { actions.overlaySheets.setRosterPanicMute(!state.rosterPanicMuted) },
            dismiss: { rosterOpen = false }
        )
    }

    private func handleOverlayDisappear() {
        if anyModalOpen {
            actions.setOverlayPaused(false)
        }
    }

    private func selectDestinationTarget(_ target: String) {
        actions.overlaySheets.selectVideoTarget(target)
        destinationOpen = false
    }

    private func pullDestinationHere() {
        actions.overlaySheets.pullScreenHere()
        destinationOpen = false
    }

    private func stopDestinationTv() {
        actions.overlaySheets.stopStreamingOnTv()
        destinationOpen = false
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
                .accessibilityIdentifier("play.overlay.viewers")
            }
            if let soundBadge = state.topSoundBadge {
                Button(action: openAudioSheet) {
                    Label(soundBadge.title, systemImage: soundBadge.symbol)
                }
                .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.warningFill, ink: DishTheme.warning))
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
            .accessibilityLabel(Text(state.dismissTitle))
            .accessibilityIdentifier("play.overlay.dismiss")
        }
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
                    .accessibilityIdentifier("play.overlay.moveScreen")
                }
                if !state.switchableApps.isEmpty {
                    switchAppButton
                }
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
                soundButton
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    var resumeButton: some View {
        Button(action: actions.dismissOverlay) {
            Label(state.resumeTitle, systemImage: DishSymbol.resume)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.primary, ink: DishTheme.onPrimary))
        .accessibilityIdentifier("play.overlay.resume")
    }

    var leaveStreamButton: some View {
        Button(action: actions.stop) {
            Label(state.leaveStreamTitle, systemImage: DishSymbol.leaveStream)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .accessibilityHint(Text(state.leaveStreamHint))
        .accessibilityIdentifier("play.overlay.leaveStream")
    }

    func closeAppButton(_ confirm: CloseAppConfirmState) -> some View {
        Button { openCloseAppDialog(confirm) } label: {
            Label(confirm.confirm, systemImage: DishSymbol.closeApp)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.errorDim, ink: DishTheme.error))
        .accessibilityHint(Text(state.closeAppHint))
        .accessibilityIdentifier("play.overlay.closeApp")
    }

    var telemetryButton: some View {
        Button(action: toggleTelemetry) {
            Label(state.telemetryTitle, systemImage: DishSymbol.telemetry)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: state.telemetryFill, ink: state.telemetryInk))
        .accessibilityAddTraits(state.telemetryOn ? .isSelected : [])
        .accessibilityIdentifier("play.overlay.telemetry")
    }

    var soundButton: some View {
        Button(action: toggleSound) {
            Label(state.soundTitle, systemImage: state.soundSymbol)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: state.soundFill, ink: state.soundInk))
        .disabled(state.soundDisabled)
        .accessibilityIdentifier("play.overlay.sound")
    }

    var audioStreamButton: some View {
        Button(action: openAudioSheet) {
            Label(state.audioStreamTitle, systemImage: DishSymbol.audioStream)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .disabled(state.soundDisabled)
        .accessibilityIdentifier("play.overlay.audioStream")
    }

    var controlsMenu: some View {
        Button(action: openControlsPopover) {
            Label(state.controlsTitle, systemImage: DishSymbol.controls)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .popover(isPresented: $controlsOpen) {
            PictureControlsPopover(
                modes: state.controlModes,
                customizeTitle: state.customizeTitle,
                selectMode: { selectControlMode($0) },
                openArrange: { openArrangeFromOverlay() }
            )
            .presentationCompactAdaptation(.popover)
        }
        .accessibilityIdentifier("play.overlay.controls")
    }

    var inputModeButton: some View {
        Button(action: toggleInputMode) {
            Label(state.inputModeTitle, systemImage: state.inputModeSymbol)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: state.inputModeFill, ink: state.inputModeInk))
        .accessibilityIdentifier("play.overlay.inputMode")
    }

    var keyboardButton: some View {
        Button(action: openKeyboardFromOverlay) {
            Label(state.keyboardTitle, systemImage: DishSymbol.keyboard)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .accessibilityIdentifier("play.overlay.keyboard")
    }

    var qualityButton: some View {
        Button(action: openQualitySheet) {
            Label(state.qualityTitle, systemImage: DishSymbol.quality)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .accessibilityIdentifier("play.overlay.quality")
    }

    var switchAppButton: some View {
        Button(action: openSwitchAppPopover) {
            Label(state.switchAppTitle, systemImage: DishSymbol.switchApp)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .popover(isPresented: $switchAppOpen) {
            SwitchAppPopover(apps: state.switchableApps, selectApp: selectSwitchApp)
                .presentationCompactAdaptation(.popover)
        }
        .accessibilityIdentifier("play.overlay.switchApp")
    }

    func toggleTelemetry() {
        actions.noteOverlayInteraction()
        actions.toggleTelemetryHud()
    }

    func toggleSound() {
        actions.noteOverlayInteraction()
        actions.togglePictureSound()
    }

    func toggleInputMode() {
        actions.noteOverlayInteraction()
        actions.toggleInputMode()
    }

    func openControlsPopover() {
        actions.noteOverlayInteraction()
        actions.setOverlayPaused(true)
        controlsOpen = true
    }

    func openAudioSheet() {
        actions.noteOverlayInteraction()
        actions.setOverlayPaused(true)
        audioSheetOpen = true
    }

    func openQualitySheet() {
        actions.noteOverlayInteraction()
        actions.setOverlayPaused(true)
        quickSettingsOpen = true
    }

    func openDestinationSheet() {
        actions.noteOverlayInteraction()
        actions.setOverlayPaused(true)
        destinationOpen = true
    }

    func openSwitchAppPopover() {
        actions.noteOverlayInteraction()
        actions.setOverlayPaused(true)
        switchAppOpen = true
    }

    func openRosterSheet() {
        actions.noteOverlayInteraction()
        actions.setOverlayPaused(true)
        rosterOpen = true
    }

    func openCloseAppDialog(_ confirm: CloseAppConfirmState) {
        actions.noteOverlayInteraction()
        actions.setOverlayPaused(true)
        closingApp = confirm
    }

    func selectControlMode(_ mode: PlayControlMode) {
        controlsOpen = false
        actions.dismissOverlay()
        actions.selectControlMode(mode)
    }

    func openArrangeFromOverlay() {
        controlsOpen = false
        actions.dismissOverlay()
        openArrange()
    }

    func openKeyboardFromOverlay() {
        actions.dismissOverlay()
        toggleKeyboard()
    }

    func selectSwitchApp(_ appId: String) {
        switchAppOpen = false
        actions.dismissOverlay()
        actions.switchPictureApp(appId)
    }
}
