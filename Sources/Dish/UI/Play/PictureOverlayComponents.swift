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
                        .foregroundStyle(DishTheme.playPillMuted)
                }
                .buttonStyle(.round)
                .accessibilityLabel(Text(dismissTitle))
                .accessibilityIdentifier("play.banner.dismiss")
            }
        }
        .padding(.vertical, DishSpace.s3)
        .padding(.horizontal, DishSpace.s6)
        .background(Capsule().fill(DishTheme.playPillSurface))
        .overlay(Capsule().strokeBorder(DishTheme.playPillBorder, lineWidth: DishSize.contrastStroke))
        .shadow(
            color: DishTheme.floatingShadow.color,
            radius: DishTheme.floatingShadow.radius,
            x: DishTheme.floatingShadow.x,
            y: DishTheme.floatingShadow.y
        )
        .allowsHitTesting(state.allowsHitTesting)
        .onChange(of: forceCloseDialog != nil) { _, open in setDialogOpen(open) }
        .onDisappear { handleBannerDisappear() }
        .modifier(CloseAppDialog(state: $forceCloseDialog, confirm: forceClose))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.statusBanner")
    }

    private func askForceClose() {
        setDialogOpen(true)
        forceCloseDialog = state.forceCloseConfirm
    }

    private func handleBannerDisappear() {
        if forceCloseDialog != nil {
            setDialogOpen(false)
        }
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

/// Actionable single-fix stream diagnostic chip (`D-102`).
struct PictureDiagnosticBannerView: View {
    let state: PictureDiagnosticBannerState
    let apply: @MainActor (StreamDiagnosticFix) -> Void

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            Image(systemName: DishSymbol.warning)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.warning)
            Text(state.message)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.onSurface)
                .lineLimit(2)
            Button(state.actionTitle) { apply(state.fix) }
                .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
                .accessibilityIdentifier("play.diagnosticFix.action")
        }
        .padding(.vertical, DishSpace.s3)
        .padding(.horizontal, DishSpace.s6)
        .background(Capsule().fill(DishTheme.playPillSurface))
        .overlay(Capsule().strokeBorder(DishTheme.playPillBorder, lineWidth: DishSize.contrastStroke))
        .accessibilityIdentifier("play.diagnosticFix")
    }
}

/// Compact popover listing PC apps for one-tap in-stream switching (`D-99`).
struct SwitchAppPopover: View {
    let apps: [PictureSwitchAppItem]
    let selectApp: @MainActor (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            ForEach(apps) { app in
                RowButton { selectApp(app.id) } label: {
                    HStack(spacing: DishSpace.s4) {
                        Text(app.name)
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.onSurface)
                        Spacer(minLength: DishSpace.s6)
                        if app.isCurrent {
                            Image(systemName: DishSymbol.check)
                                .font(DishFont.detail)
                                .foregroundStyle(DishTheme.primary)
                        }
                    }
                    .frame(minHeight: DishSize.cardActionHeight)
                    .contentShape(Rectangle())
                }
            }
        }
        .padding(.horizontal, DishSpace.s6)
        .padding(.vertical, DishSpace.s4)
    }
}

/// Compact popover listing the 5 D-108 control modes (`Clean`, `Trackpad`,
/// `Direct touch`, `Gamepad`, `Hybrid`) plus Customize controls while keeping
/// the command overlay's 4 s auto-dismiss timer paused for as long as it is open.
struct PictureControlsPopover: View {
    let modes: [PlayControlModeOption]
    let customizeTitle: String
    let selectMode: @MainActor (PlayControlMode) -> Void
    let openArrange: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            ForEach(modes) { option in
                RowButton { selectMode(option.mode) } label: {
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
            Divider()
            RowButton(action: openArrange) {
                Label(customizeTitle, systemImage: DishSymbol.arrange)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.primary)
                    .frame(maxWidth: .infinity, minHeight: DishSize.cardActionHeight, alignment: .leading)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, DishSpace.s6)
        .padding(.vertical, DishSpace.s4)
    }
}

/// Capsule button style for peer actions in the D-96 Command Overlay.
struct OverlayActionButtonStyle: ButtonStyle {
    let fill: Color
    let ink: Color

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DishFont.fix)
            .foregroundStyle(ink)
            .lineLimit(1)
            .padding(.horizontal, DishSpace.s5)
            .frame(minHeight: DishSize.cardActionHeight)
            .background(Capsule().fill(fill))
            .overlay(Capsule().fill(DishTheme.pressWash).opacity(layerOpacity(shown: configuration.isPressed)))
            .scaleEffect(pressedScale(pressed: configuration.isPressed))
            .opacity(isEnabled ? 1 : DishOpacity.disabled)
            .animation(pressAnimation(pressed: configuration.isPressed), value: configuration.isPressed)
            .hoverEffect(.highlight)
            .contentShape(Capsule())
    }
}
