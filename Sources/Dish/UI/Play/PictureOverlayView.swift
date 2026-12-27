// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// D-96 top-left opt-in Live Telemetry HUD: 2 Hz tabular mono, dark semi-transparent
/// rounded badge, strictly non-interactive (`.allowsHitTesting(false)`), shifting
/// smoothly below the command overlay top bar when summoned.
struct PictureTelemetryHudView: View {
    let state: TelemetryHudState
    let topOffset: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            ForEach(Array(state.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(DishFont.monoDetail)
                    .monospacedDigit()
                    .foregroundStyle(DishTheme.onSurface)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, DishSpace.s4)
        .padding(.horizontal, DishSpace.s5)
        .background(
            RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous)
                .fill(DishTheme.telemetryHudFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.contrastStroke)
        )
        .padding(.top, topOffset)
        .animation(DishMotion.pressOut, value: topOffset)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("play.telemetryHud")
    }
}

/// D-96 priority-ordered transient non-blocking status banner shown top-center
/// strictly for abnormal or in-flight states (`Starting…`, `Stopped responding`,
/// `Screen not available`, `Closing…`, `<App> is still running.` + `Force close`,
/// `Couldn’t play the sound`, `Sound off`).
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

/// D-96 subtle top-center `36 × 4 pt` summon capsule inside a `44 pt` hit zone
/// shown strictly when a touch layer (`Gamepad`/`Touchpad`/`Mouse`) is active
/// over live video and the command overlay is hidden.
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

/// D-96 on-demand translucent Command Overlay over a live PC video surface:
/// soft top + bottom edge scrims, `<App> · <PC>` title + dismiss `×`, and a
/// floating bottom peer-action cluster (`Resume`, `Leave stream`, `Close app`,
/// `Telemetry`, `Mute`/`Unmute`, `Controls`).
struct PictureCommandOverlay: View {
    let state: PictureOverlayState
    let actions: PlayActions
    let openArrange: @MainActor () -> Void
    var toggleKeyboard: @MainActor () -> Void = {}

    @State private var closingApp: CloseAppConfirmState?
    @State private var controlsOpen = false
    @State private var quickSettingsOpen = false
    @State private var switchAppOpen = false

    private var anyModalOpen: Bool {
        pictureOverlayAnyModalOpen(
            closingDialog: closingApp != nil,
            controlsOpen: controlsOpen,
            quickSettingsOpen: quickSettingsOpen,
            switchAppOpen: switchAppOpen
        )
    }

    var body: some View {
        ZStack {
            scrimLayer
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomCluster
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.commandOverlay")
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
        HStack(spacing: DishSpace.s4) {
            Text(state.title)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
                .lineLimit(1)
                .accessibilityIdentifier("play.overlay.title")
            if let soundBadge = state.topSoundBadge {
                Button(action: actions.togglePictureSound) {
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

    private var bottomCluster: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s3) {
                resumeButton
                leaveStreamButton
                inputModeButton
                if state.isDesktopMode {
                    keyboardButton
                }
                if !state.switchableApps.isEmpty {
                    switchAppButton
                }
                qualityButton
                if let closeConfirm = state.closeAppConfirm {
                    closeAppButton(closeConfirm)
                }
                telemetryButton
                soundButton
                controlsMenu
            }
            .padding(.horizontal, DishSpace.s4)
            .padding(.vertical, DishSpace.s3)
        }
        .fixedSize(horizontal: false, vertical: true)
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

    private var soundButton: some View {
        Button(action: actions.togglePictureSound) {
            Label(state.soundTitle, systemImage: state.soundSymbol)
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

    private var controlsMenu: some View {
        Button { controlsOpen = true } label: {
            Label(state.controlsTitle, systemImage: DishSymbol.controls)
        }
        .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceDim, ink: DishTheme.onSurface))
        .popover(isPresented: $controlsOpen) {
            PictureControlsPopover(
                controls: state.controls,
                arrangeTitle: state.arrangeTitle,
                selectControl: selectControl,
                openArrange: openArrangeFromOverlay
            )
            .presentationCompactAdaptation(.popover)
        }
        .accessibilityIdentifier("play.overlay.controls")
    }

    private func selectControl(_ next: PlayScreen) {
        controlsOpen = false
        actions.dismissOverlay()
        actions.selectScreen(next)
    }

    private func openArrangeFromOverlay() {
        controlsOpen = false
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

/// Compact popover listing D-96 touch control layers while keeping the
/// command overlay's 4 s auto-dismiss timer paused for as long as it is open.
private struct PictureControlsPopover: View {
    let controls: [PlayPillControlOption]
    let arrangeTitle: String?
    let selectControl: @MainActor (PlayScreen) -> Void
    let openArrange: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            ForEach(controls) { option in
                RowButton { selectControl(option.screen) } label: {
                    HStack(spacing: DishSpace.s4) {
                        Label(option.title, systemImage: option.symbol)
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.onSurface)
                        Spacer(minLength: DishSpace.s6)
                        if option.selected {
                            Image(systemName: DishSymbol.check)
                                .font(DishFont.detail)
                                .foregroundStyle(DishTheme.primary)
                        }
                    }
                    .frame(minHeight: DishSize.cardActionHeight)
                    .contentShape(Rectangle())
                }
            }
            if let arrangeTitle {
                Divider()
                RowButton(action: openArrange) {
                    Label(arrangeTitle, systemImage: DishSymbol.arrange)
                        .font(DishFont.body)
                        .foregroundStyle(DishTheme.primary)
                        .frame(maxWidth: .infinity, minHeight: DishSize.cardActionHeight, alignment: .leading)
                        .contentShape(Rectangle())
                }
            }
        }
        .padding(.horizontal, DishSpace.s6)
        .padding(.vertical, DishSpace.s4)
    }
}
