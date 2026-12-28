// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// D-105 14-field top-left opt-in Live Telemetry HUD: 2 Hz tabular mono, dark
/// invariant scrim (`0.92`) + border (`outlineStrong`) + light text (`#E6ECFF`),
/// strictly non-interactive (`.allowsHitTesting(false)`).
struct PictureTelemetryHudView: View {
    let state: TelemetryHudState
    let topOffset: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            if !state.primaryLine.isEmpty {
                Text(state.primaryLine)
                    .font(DishFont.monoDetail)
                    .monospacedDigit()
                    .foregroundStyle(DishTheme.telemetryHudText)
                    .lineLimit(2)
            }
            ForEach(Array(state.secondaryLines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(DishFont.monoDetail)
                    .monospacedDigit()
                    .foregroundStyle(DishTheme.telemetryHudMuted)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, DishSpace.s4)
        .padding(.horizontal, DishSpace.s5)
        .background(
            RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous)
                .fill(DishTheme.telemetryHudScrim)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous)
                .strokeBorder(DishTheme.telemetryHudBorder, lineWidth: DishSize.contrastStroke)
        )
        .padding(.top, topOffset)
        .animation(DishMotion.pressOut, value: topOffset)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("play.telemetryHud")
    }
}

/// D-96 priority-ordered transient non-blocking status banner shown top-center
/// strictly for abnormal or in-flight states.
struct PictureBannerView: View {
    let state: PictureBannerState
    let forceClose: @MainActor (String) -> Void
    let dismiss: @MainActor () -> Void
    let setDialogOpen: @MainActor (Bool) -> Void

    @State private var forceCloseDialog: CloseAppConfirmState?

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            StatusMarkView(mark: state.mark)
            Text(state.text)
                .font(DishFont.detail)
                .foregroundStyle(state.textColor)
                .lineLimit(2)
            if let forceConfirm = state.forceCloseConfirm {
                Button(forceConfirm.buttonTitle, action: askForceClose)
                    .buttonStyle(DishFixButtonStyle(tint: DishTheme.error))
                    .accessibilityIdentifier("play.banner.forceClose")
            }
            if let dismissTitle = state.dismissTitle {
                Button(action: dismiss) {
                    Image(systemName: DishSymbol.close)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
                .buttonStyle(.round)
                .accessibilityLabel(Text(dismissTitle))
                .accessibilityIdentifier("play.banner.dismiss")
            }
        }
        .padding(.vertical, DishSpace.s3)
        .padding(.horizontal, DishSpace.s6)
        .background(Capsule().fill(DishTheme.surfaceFloating))
        .overlay(Capsule().strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke))
        .shadow(
            color: DishTheme.floatingShadow.color,
            radius: DishTheme.floatingShadow.radius,
            x: DishTheme.floatingShadow.x,
            y: DishTheme.floatingShadow.y
        )
        .allowsHitTesting(state.forceCloseConfirm != nil)
        .onChange(of: forceCloseDialog != nil) { _, open in setDialogOpen(open) }
        .onDisappear { setDialogOpen(false) }
        .modifier(CloseAppDialog(state: $forceCloseDialog, confirm: forceClose))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.statusBanner")
    }

    private func askForceClose() {
        forceCloseDialog = state.forceCloseConfirm
    }
}

/// D-96 subtle top-center `36 × 4 pt` summon capsule inside a `44 pt` hit zone.
struct PictureSummonHandle: View {
    let label: String
    let summon: @MainActor () -> Void

    var body: some View {
        Button(action: summon) {
            Capsule()
                .fill(DishTheme.summonHandle)
                .frame(width: DishSize.summonHandleWidth, height: DishSize.summonHandleHeight)
                .frame(minWidth: DishSize.cardActionHeight, minHeight: DishSize.cardActionHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.capsule)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier("play.summonHandle")
    }
}

/// D-96 + D-105..D-108 2-row floating Command Overlay over live PC video:
/// - Top bar: `<App> · <PC>`, Input Policy badge, Admin `N viewers` roster pill,
///   sound warning badge, and dismiss `×`.
/// - Row 1 (Controls & Input): 5-mode control bar (`Clean`, `Trackpad`, `Direct touch`,
///   `Gamepad`, `Hybrid`), always-visible `Keyboard`, `Game`/`Desktop` mode, `Customize`.
/// - Row 2 (Session & Media): `Resume`, `Leave stream`, `Close app`, `Switch app`,
///   `Move screen`, `Quality`, `Audio stream`, `Telemetry`.
struct PictureCommandOverlay: View {
    let state: PictureOverlayState
    let actions: PlayActions
    let openArrange: @MainActor () -> Void
    var toggleKeyboard: @MainActor () -> Void = {}

    @Environment(AppModel.self) private var model
    @State private var closingApp: CloseAppConfirmState?
    @State private var quickSettingsOpen = false
    @State private var switchAppOpen = false
    @State private var audioSheetOpen = false
    @State private var destinationOpen = false
    @State private var rosterOpen = false

    private var anyModalOpen: Bool {
        pictureOverlayAnyModalOpenExtended(
            closingDialog: closingApp != nil,
            controlsOpen: false,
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
        .onDisappear { actions.setOverlayPaused(false) }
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
            PlayAudioStreamSheet(pcId: state.pcId, dismiss: { audioSheetOpen = false })
        }
        .sheet(isPresented: $destinationOpen) {
            PlayDestinationSheet(pcId: state.pcId, onDismiss: { destinationOpen = false })
        }
        .sheet(isPresented: $rosterOpen) {
            rosterSheetContent
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.commandOverlay")
    }

    private var rosterSheetContent: some View {
        let facts = model.multiStreamFacts(for: state.pcId)
        return StreamRosterSheet(
            state: streamRosterSheetState(facts: facts),
            switchDisplay: { model.switchMultiStreamDisplay($0, on: state.pcId) },
            updatePolicy: { streamId, policy in model.updateStreamInputPolicy(policy, streamId: streamId, on: state.pcId) },
            kickViewer: { model.stopPeerStream($0, on: state.pcId) },
            togglePanicMute: { model.setRosterPanicMute(!facts.panicMuted, on: state.pcId) },
            dismiss: { rosterOpen = false }
        )
    }

    private var scrimLayer: some View {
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

    private var topBar: some View {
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
                Button { rosterOpen = true } label: {
                    Label(viewersTitle, systemImage: DishSymbol.viewers)
                }
                .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceFloating, ink: DishTheme.onSurface))
                .accessibilityIdentifier("play.overlay.viewers")
            }
            if let soundBadge = state.topSoundBadge {
                Button { audioSheetOpen = true } label: {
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

    private var bottomTwoRowDock: some View {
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

    private var controlsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s2) {
                ForEach(state.controlModes) { option in
                    Button { selectControlMode(option.mode) } label: {
                        Label(option.title, systemImage: option.symbol)
                    }
                    .buttonStyle(OverlayActionButtonStyle(fill: option.fill, ink: option.ink))
                    .accessibilityAddTraits(option.selected ? .isSelected : [])
                }
                keyboardButton
                inputModeButton
                Button(action: openArrangeFromOverlay) {
                    Label(state.customizeTitle, systemImage: DishSymbol.arrange)
                }
                .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
                .accessibilityIdentifier("play.overlay.customize")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var sessionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s2) {
                resumeButton
                leaveStreamButton
                if let closeConfirm = state.closeAppConfirm {
                    closeAppButton(closeConfirm)
                }
                if !state.switchableApps.isEmpty {
                    switchAppButton
                }
                if let moveTitle = state.moveScreenTitle {
                    Button { destinationOpen = true } label: {
                        Label(moveTitle, systemImage: DishSymbol.moveScreen)
                    }
                    .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
                    .accessibilityIdentifier("play.overlay.moveScreen")
                }
                qualityButton
                audioStreamButton
                telemetryButton
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var resumeButton: some View {
        Button(action: actions.dismissOverlay) {
            Label(state.resumeTitle, systemImage: DishSymbol.resume)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.primary, ink: DishTheme.onPrimary))
        .accessibilityIdentifier("play.overlay.resume")
    }

    private var leaveStreamButton: some View {
        Button(action: actions.stop) {
            Label(state.leaveStreamTitle, systemImage: DishSymbol.leaveStream)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .accessibilityHint(Text(state.leaveStreamHint))
        .accessibilityIdentifier("play.overlay.leaveStream")
    }

    private func closeAppButton(_ confirm: CloseAppConfirmState) -> some View {
        Button { closingApp = confirm } label: {
            Label(confirm.confirm, systemImage: DishSymbol.closeApp)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.errorDim, ink: DishTheme.error))
        .accessibilityHint(Text(state.closeAppHint))
        .accessibilityIdentifier("play.overlay.closeApp")
    }

    private var telemetryButton: some View {
        Button(action: actions.toggleTelemetryHud) {
            Label(state.telemetryTitle, systemImage: DishSymbol.telemetry)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: state.telemetryFill, ink: state.telemetryInk))
        .accessibilityAddTraits(state.telemetryOn ? .isSelected : [])
        .accessibilityIdentifier("play.overlay.telemetry")
    }

    private var audioStreamButton: some View {
        Button { audioSheetOpen = true } label: {
            Label(state.audioStreamTitle, systemImage: DishSymbol.audioStream)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: state.soundFill, ink: state.soundInk))
        .disabled(state.soundDisabled)
        .accessibilityIdentifier("play.overlay.sound")
    }

    private var inputModeButton: some View {
        Button(action: actions.toggleInputMode) {
            Label(state.inputModeTitle, systemImage: state.inputModeSymbol)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: state.inputModeFill, ink: state.inputModeInk))
        .accessibilityIdentifier("play.overlay.inputMode")
    }

    private var keyboardButton: some View {
        Button(action: openKeyboardFromOverlay) {
            Label(state.keyboardTitle, systemImage: DishSymbol.keyboard)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .accessibilityIdentifier("play.overlay.keyboard")
    }

    private var qualityButton: some View {
        Button { quickSettingsOpen = true } label: {
            Label(state.qualityTitle, systemImage: DishSymbol.quality)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .accessibilityIdentifier("play.overlay.quality")
    }

    private var switchAppButton: some View {
        Button { switchAppOpen = true } label: {
            Label(state.switchAppTitle, systemImage: DishSymbol.switchApp)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .popover(isPresented: $switchAppOpen) {
            SwitchAppPopover(apps: state.switchableApps, selectApp: selectSwitchApp)
                .presentationCompactAdaptation(.popover)
        }
        .accessibilityIdentifier("play.overlay.switchApp")
    }

    private func selectControlMode(_ mode: PlayControlMode) {
        actions.dismissOverlay()
        actions.selectControlMode(mode)
    }

    private func openArrangeFromOverlay() {
        actions.dismissOverlay()
        openArrange()
    }

    private func openKeyboardFromOverlay() {
        actions.dismissOverlay()
        toggleKeyboard()
    }

    private func selectSwitchApp(_ appId: String) {
        switchAppOpen = false
        actions.dismissOverlay()
        actions.switchPictureApp(appId)
    }
}
