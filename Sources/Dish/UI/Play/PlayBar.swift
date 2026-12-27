// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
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
    let toggleTelemetryHud: @MainActor () -> Void
    let closePictureApp: @MainActor (String) -> Void
    let forceClosePictureApp: @MainActor (String) -> Void
    let dismissStillRunning: @MainActor () -> Void
    let toggleOverlay: @MainActor () -> Void
    let summonOverlay: @MainActor () -> Void
    let dismissOverlay: @MainActor () -> Void
    let setOverlayPaused: @MainActor (Bool) -> Void
    let toggleInputMode: @MainActor () -> Void
    let setDesktopTouchStyle: @MainActor (DesktopTouchStyle) -> Void
    let switchPictureApp: @MainActor (String) -> Void
    let sendDesktopKey: @MainActor (Bool, UInt16) -> Void
    let sendDesktopText: @MainActor (String) -> Void
    let sendDesktopPointerAbs: @MainActor (Float, Float, UInt8) -> Void
    let sendDesktopPointerRel: @MainActor (Int16, Int16, UInt8, Int16, Int16) -> Void
    let updateQuickSettings: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    let resetQuickSettings: @MainActor () -> Void
    let saveSessionForGame: @MainActor () -> Void
    let saveSessionForPc: @MainActor () -> Void
    let applyDiagnosticFix: @MainActor (StreamDiagnosticFix) -> Void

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
        toggleTelemetryHud: @escaping @MainActor () -> Void = {},
        closePictureApp: @escaping @MainActor (String) -> Void = { _ in },
        forceClosePictureApp: @escaping @MainActor (String) -> Void = { _ in },
        dismissStillRunning: @escaping @MainActor () -> Void = {},
        toggleOverlay: @escaping @MainActor () -> Void = {},
        summonOverlay: @escaping @MainActor () -> Void = {},
        dismissOverlay: @escaping @MainActor () -> Void = {},
        setOverlayPaused: @escaping @MainActor (Bool) -> Void = { _ in },
        toggleInputMode: @escaping @MainActor () -> Void = {},
        setDesktopTouchStyle: @escaping @MainActor (DesktopTouchStyle) -> Void = { _ in },
        switchPictureApp: @escaping @MainActor (String) -> Void = { _ in },
        sendDesktopKey: @escaping @MainActor (Bool, UInt16) -> Void = { _, _ in },
        sendDesktopText: @escaping @MainActor (String) -> Void = { _ in },
        sendDesktopPointerAbs: @escaping @MainActor (Float, Float, UInt8) -> Void = { _, _, _ in },
        sendDesktopPointerRel: @escaping @MainActor (Int16, Int16, UInt8, Int16, Int16) -> Void = { _, _, _, _, _ in },
        updateQuickSettings: @escaping @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void = { _ in },
        resetQuickSettings: @escaping @MainActor () -> Void = {},
        saveSessionForGame: @escaping @MainActor () -> Void = {},
        saveSessionForPc: @escaping @MainActor () -> Void = {},
        applyDiagnosticFix: @escaping @MainActor (StreamDiagnosticFix) -> Void = { _ in }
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
        self.toggleTelemetryHud = toggleTelemetryHud
        self.closePictureApp = closePictureApp
        self.forceClosePictureApp = forceClosePictureApp
        self.dismissStillRunning = dismissStillRunning
        self.toggleOverlay = toggleOverlay
        self.summonOverlay = summonOverlay
        self.dismissOverlay = dismissOverlay
        self.setOverlayPaused = setOverlayPaused
        self.toggleInputMode = toggleInputMode
        self.setDesktopTouchStyle = setDesktopTouchStyle
        self.switchPictureApp = switchPictureApp
        self.sendDesktopKey = sendDesktopKey
        self.sendDesktopText = sendDesktopText
        self.sendDesktopPointerAbs = sendDesktopPointerAbs
        self.sendDesktopPointerRel = sendDesktopPointerRel
        self.updateQuickSettings = updateQuickSettings
        self.resetQuickSettings = resetQuickSettings
        self.saveSessionForGame = saveSessionForGame
        self.saveSessionForPc = saveSessionForPc
        self.applyDiagnosticFix = applyDiagnosticFix
    }
}

/// C3: the way out of controller-only play screens, a back chevron beside the PC pill.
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
