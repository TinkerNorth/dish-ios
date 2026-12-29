// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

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
        .background(Capsule().fill(DishTheme.surfaceFloating))
        .overlay(Capsule().strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke))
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
