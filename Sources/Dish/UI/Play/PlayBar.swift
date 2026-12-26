// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// What a play screen's controls and its way out do: each one an intent.
struct PlayActions {
    let pad: @MainActor (OnScreenPadEvent) -> Void
    let touch: @MainActor (TouchSurfaceEvent) -> Void
    /// A tap on the gamepad's touchpad: its click.
    let tap: @MainActor () -> Void
    let stop: @MainActor () -> Void
    let selectSkin: @MainActor (PadSkin) -> Void
    let updateCluster: @MainActor (PadCluster, PadClusterLayout) -> Void
    let resetArrangement: @MainActor () -> Void
    let reconnect: @MainActor () -> Void
    let selectScreen: @MainActor (PlayScreen) -> Void
    let togglePictureSound: @MainActor () -> Void
    let closePictureApp: @MainActor (String) -> Void
    let surfaceTouched: @MainActor () -> Void
    let setPicturePillMenuOpen: @MainActor (Bool) -> Void

    init(
        pad: @escaping @MainActor (OnScreenPadEvent) -> Void,
        touch: @escaping @MainActor (TouchSurfaceEvent) -> Void,
        tap: @escaping @MainActor () -> Void,
        stop: @escaping @MainActor () -> Void,
        selectSkin: @escaping @MainActor (PadSkin) -> Void = { _ in },
        updateCluster: @escaping @MainActor (PadCluster, PadClusterLayout) -> Void = { _, _ in },
        resetArrangement: @escaping @MainActor () -> Void = {},
        reconnect: @escaping @MainActor () -> Void = {},
        selectScreen: @escaping @MainActor (PlayScreen) -> Void = { _ in },
        togglePictureSound: @escaping @MainActor () -> Void = {},
        closePictureApp: @escaping @MainActor (String) -> Void = { _ in },
        surfaceTouched: @escaping @MainActor () -> Void = {},
        setPicturePillMenuOpen: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.pad = pad
        self.touch = touch
        self.tap = tap
        self.stop = stop
        self.selectSkin = selectSkin
        self.updateCluster = updateCluster
        self.resetArrangement = resetArrangement
        self.reconnect = reconnect
        self.selectScreen = selectScreen
        self.togglePictureSound = togglePictureSound
        self.closePictureApp = closePictureApp
        self.surfaceTouched = surfaceTouched
        self.setPicturePillMenuOpen = setPicturePillMenuOpen
    }
}

/// C3: the way out of every play screen, a back chevron beside the PC pill.
/// It closes the screen and keeps the on-screen controller's binding.
struct PlayBackButton: View {
    let title: String
    var hint = ""
    var size: CGFloat = DishSize.padRound
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: DishSymbol.back)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
                .frame(width: size, height: size)
                .background(Circle().fill(DishTheme.surface))
                .overlay(Circle().stroke(DishTheme.outline, lineWidth: DishSize.padStroke))
        }
        .buttonStyle(.round)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(hint))
    }
}

/// A play screen's name at the top bar's leading edge, its glyph before it.
struct PlayEyebrow: View {
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: DishSpace.s3) {
            Image(systemName: symbol).font(DishFont.headline).foregroundStyle(DishTheme.primary)
            SectionEyebrow(title: title, color: DishTheme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }
}

/// D-91 Play pill overflow menu over a live PC picture: Controls layer picker,
/// Sound here toggle/disabled reason, mono tabular Picture figures, and Close app.
struct PicturePillMenuButton: View {
    let state: PlayPillMenuState
    var size: CGFloat = DishSize.padRound
    let selectScreen: @MainActor (PlayScreen) -> Void
    let toggleSound: @MainActor () -> Void
    let closeApp: @MainActor (String) -> Void
    var setMenuOpen: @MainActor (Bool) -> Void = { _ in }

    @State private var closingApp: CloseAppConfirmState?

    var body: some View {
        Menu {
            Menu(state.controlsTitle) {
                ForEach(state.controls) { option in
                    Button {
                        setMenuOpen(false)
                        selectScreen(option.screen)
                    } label: {
                        controlLabel(option)
                    }
                }
            }
            soundMenuItem
            if let statsTitle = state.pictureStatsTitle {
                Text(statsTitle)
                    .font(DishFont.numeric)
            }
            if let closeConfirm = state.closeAppConfirm {
                Divider()
                Button(closeConfirm.confirm, role: .destructive) {
                    closingApp = closeConfirm
                }
            }
        } label: {
            Image(systemName: DishSymbol.pillMenu)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
                .frame(width: size, height: size)
                .background(Circle().fill(DishTheme.surface))
                .overlay(Circle().stroke(DishTheme.outline, lineWidth: DishSize.padStroke))
        }
        .simultaneousGesture(TapGesture().onEnded { setMenuOpen(true) })
        .accessibilityLabel(Text(state.menuLabel))
        .onChange(of: closingApp != nil) { _, open in
            setMenuOpen(open)
        }
        .onDisappear {
            setMenuOpen(false)
        }
        .modifier(CloseAppDialog(state: $closingApp, confirm: closeApp))
    }

    @ViewBuilder
    private func controlLabel(_ option: PlayPillControlOption) -> some View {
        if option.selected {
            Label(option.title, systemImage: DishSymbol.check)
        } else {
            Label(option.title, systemImage: option.symbol)
        }
    }

    @ViewBuilder private var soundMenuItem: some View {
        if let disabledDetail = state.soundDisabledDetail {
            Button {
                setMenuOpen(false)
                toggleSound()
            } label: {
                Label(disabledDetail, systemImage: state.soundSymbol)
            }
            .disabled(true)
        } else {
            Button {
                setMenuOpen(false)
                toggleSound()
            } label: {
                Label(state.soundTitle, systemImage: state.soundSymbol)
            }
            .disabled(state.soundDisabled)
        }
    }
}
