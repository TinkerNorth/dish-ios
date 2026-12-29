// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Actions routed out of `TVCommandOverlay`.
package struct TVOverlayActions {
    package let resume: @MainActor () -> Void
    package let leaveStream: @MainActor () -> Void
    package let closeApp: @MainActor (String) -> Void
    package let toggleInputMode: @MainActor () -> Void
    package let openKeyboard: @MainActor () -> Void
    package let switchApp: @MainActor (String) -> Void
    package let openAudioDrawer: @MainActor () -> Void
    package let openDestinationDrawer: @MainActor () -> Void
    package let openRosterDrawer: @MainActor () -> Void
    package let cycleTelemetry: @MainActor () -> Void
    package let openQuickSettings: @MainActor () -> Void
    package let noteInteraction: @MainActor () -> Void
    package let setDialogOpen: @MainActor (Bool) -> Void

    package init(
        resume: @escaping @MainActor () -> Void,
        leaveStream: @escaping @MainActor () -> Void,
        closeApp: @escaping @MainActor (String) -> Void,
        toggleInputMode: @escaping @MainActor () -> Void,
        openKeyboard: @escaping @MainActor () -> Void = {},
        switchApp: @escaping @MainActor (String) -> Void,
        openAudioDrawer: @escaping @MainActor () -> Void = {},
        openDestinationDrawer: @escaping @MainActor () -> Void = {},
        openRosterDrawer: @escaping @MainActor () -> Void = {},
        toggleSound: (@MainActor () -> Void)? = nil,
        cycleTelemetry: @escaping @MainActor () -> Void,
        openQuickSettings: @escaping @MainActor () -> Void,
        noteInteraction: @escaping @MainActor () -> Void,
        setDialogOpen: @escaping @MainActor (Bool) -> Void
    ) {
        self.resume = resume
        self.leaveStream = leaveStream
        self.closeApp = closeApp
        self.toggleInputMode = toggleInputMode
        self.openKeyboard = openKeyboard
        self.switchApp = switchApp
        self.openAudioDrawer = toggleSound ?? openAudioDrawer
        self.openDestinationDrawer = openDestinationDrawer
        self.openRosterDrawer = openRosterDrawer
        self.cycleTelemetry = cycleTelemetry
        self.openQuickSettings = openQuickSettings
        self.noteInteraction = noteInteraction
        self.setDialogOpen = setDialogOpen
    }
}

/// Focus identifiers for `TVCommandOverlay`, placing initial focus squarely on
/// `Leave stream` whenever summoned (`D-96`, `D-97`).
private enum TVOverlayFocus: Hashable {
    case resume
    case leaveStream
    case closeApp
    case inputMode
    case keyboard
    case switchApp
    case moveScreen
    case viewers
    case sound
    case telemetry
    case quickSettings
}

/// D-96 / D-97 / D-99 / D-101 / D-105..D-107 translucent 10-foot Play Command Overlay
/// inside Apple TV's `90 × 60 pt` safe area. Initial focus lands on `Leave stream`.
package struct TVCommandOverlay: View {
    let screenPlay: ScreenPlayFacts
    let actions: TVOverlayActions

    @FocusState private var focusedItem: TVOverlayFocus?
    @State private var showSwitchAppStrip = false
    @State private var confirmCloseApp = false

    private let words = L10n.app

    package var body: some View {
        ZStack {
            edgeScrims
            VStack(spacing: DishSpace.s6) {
                topBar
                Spacer(minLength: 0)
                if showSwitchAppStrip, !screenPlay.pictureApps.isEmpty {
                    switchAppStrip
                }
                bottomBar
            }
            .tvOverscanSafeArea()
        }
        .onAppear(perform: focusLeaveStream)
        .onChange(of: focusedItem) { _, _ in actions.noteInteraction() }
        .onChange(of: confirmCloseApp) { _, open in actions.setDialogOpen(open) }
        .onChange(of: showSwitchAppStrip) { _, open in actions.setDialogOpen(open) }
        .onDisappear { actions.setDialogOpen(false) }
        .confirmationDialog(
            closeConfirmTitle,
            isPresented: $confirmCloseApp,
            titleVisibility: .visible
        ) {
            if let appId = screenPlay.pictureAppId {
                Button(words.closeAppAction, role: .destructive) {
                    actions.closeApp(appId)
                }
            }
            Button(words.cancel, role: .cancel) {}
        } message: {
            Text(paragraph(words.closeAppConfirmBody, words.closeAppStopsEverywhereNote))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.commandOverlay")
    }

    private var edgeScrims: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [DishTheme.overlayScrim, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: DishSize.overlayScrimHeight + TVMetrics.space24)
            Spacer(minLength: 0)
            LinearGradient(colors: [.clear, DishTheme.overlayScrim], startPoint: .top, endPoint: .bottom)
                .frame(height: DishSize.overlayScrimHeight + TVMetrics.space24)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var topBar: some View {
        HStack(spacing: DishSpace.s6) {
            Text(overlayTitle)
                .font(DishFont.title)
                .foregroundStyle(DishTheme.onSurface)
                .lineLimit(1)
                .accessibilityIdentifier("play.overlay.title")
            if screenPlay.pictureSoundSupported, !screenPlay.pictureSoundHere {
                Button(action: actions.openAudioDrawer) {
                    Label(soundBadgeTitle, systemImage: DishSymbol.soundOff)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                .accessibilityIdentifier("play.overlay.soundBadge")
            }
            Spacer(minLength: 0)
        }
    }

    private var bottomBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s5) {
                Button(action: actions.resume) {
                    Label(words.resumeAction, systemImage: DishSymbol.resume)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .focused($focusedItem, equals: .resume)
                .accessibilityIdentifier("play.overlay.resume")

                Button(action: actions.leaveStream) {
                    Label(words.leaveStreamAction, systemImage: DishSymbol.leaveStream)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                .focused($focusedItem, equals: .leaveStream)
                .accessibilityIdentifier("play.overlay.leaveStream")

                if canCloseActiveApp {
                    Button { confirmCloseApp = true } label: {
                        Label(words.closeAppAction, systemImage: DishSymbol.closeApp)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: .destructive, compact: true))
                    .focused($focusedItem, equals: .closeApp)
                    .accessibilityIdentifier("play.overlay.closeApp")
                }

                Button(action: actions.toggleInputMode) {
                    Label(inputModeTitle, systemImage: DishSymbol.desktopMode)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: isDesktopMode ? .tonal : .subtle, compact: true))
                .focused($focusedItem, equals: .inputMode)
                .accessibilityIdentifier("play.overlay.inputMode")

                Button(action: actions.openKeyboard) {
                    Label(words.keyboardLabel, systemImage: DishSymbol.keyboard)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                .focused($focusedItem, equals: .keyboard)
                .accessibilityIdentifier("play.overlay.keyboard")

                if !screenPlay.pictureApps.isEmpty {
                    Button { showSwitchAppStrip.toggle() } label: {
                        Label(words.switchAppAction, systemImage: DishSymbol.switchApp)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: showSwitchAppStrip ? .tonal : .subtle, compact: true))
                    .focused($focusedItem, equals: .switchApp)
                    .accessibilityIdentifier("play.overlay.switchApp")
                }

                if screenPlay.pictureIsSatellite {
                    Button(action: actions.openDestinationDrawer) {
                        Label(words.moveScreenAction, systemImage: DishSymbol.moveScreen)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                    .focused($focusedItem, equals: .moveScreen)
                    .accessibilityIdentifier("play.overlay.moveScreen")
                }

                if screenPlay.pictureMultiStreamFacts.enabled {
                    Button(action: actions.openRosterDrawer) {
                        Label(words.viewersCount(max(1, screenPlay.pictureMultiStreamFacts.roster.count)), systemImage: DishSymbol.viewers)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                    .focused($focusedItem, equals: .viewers)
                    .accessibilityIdentifier("play.overlay.viewers")
                }

                Button(action: actions.openAudioDrawer) {
                    Label(words.audioStreamTitle, systemImage: DishSymbol.audioStream)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: screenPlay.pictureSoundHere ? .tonal : .subtle, compact: true))
                .disabled(!screenPlay.pictureSoundSupported)
                .focused($focusedItem, equals: .sound)
                .accessibilityIdentifier("play.overlay.sound")

                Button(action: actions.cycleTelemetry) {
                    Label(telemetryButtonTitle, systemImage: DishSymbol.telemetry)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: screenPlay.pictureTelemetryHudEnabled ? .tonal : .subtle, compact: true))
                .focused($focusedItem, equals: .telemetry)
                .accessibilityIdentifier("play.overlay.telemetry")

                Button(action: actions.openQuickSettings) {
                    Label(words.streamQualityTitle, systemImage: DishSymbol.quality)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                .focused($focusedItem, equals: .quickSettings)
                .accessibilityIdentifier("play.overlay.quality")
            }
            .padding(.horizontal, DishSpace.s6)
            .padding(.vertical, DishSpace.s4)
        }
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.floatingRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TVMetrics.floatingRadius, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
        )
        .focusSection()
    }

    private var switchAppStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s4) {
                ForEach(screenPlay.pictureApps, id: \.id) { app in
                    let isCurrent = app.id == screenPlay.pictureAppId
                    Button { selectSwitchApp(app.id) } label: {
                        HStack(spacing: DishSpace.s3) {
                            Text(app.name.isEmpty ? app.id : app.name)
                            if isCurrent {
                                Image(systemName: DishSymbol.check)
                            }
                        }
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: isCurrent ? .tonal : .subtle, compact: true))
                    .accessibilityIdentifier("play.switchApp.\(app.id)")
                }
            }
            .padding(.horizontal, DishSpace.s6)
            .padding(.vertical, DishSpace.s4)
        }
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .focusSection()
    }

    private var overlayTitle: String {
        let pc = screenPlay.activePicturePcName ?? screenPlay.activePicturePcId ?? words.pc
        if let app = screenPlay.pictureAppName, !app.isEmpty {
            return [app, pc].joined(separator: lineSeparator)
        }
        return pc
    }

    private var isDesktopMode: Bool {
        screenPlay.pictureSessionInputMode == .desktop
    }

    private var inputModeTitle: String {
        isDesktopMode ? words.desktopMode : words.gameMode
    }

    private var canCloseActiveApp: Bool {
        guard !screenPlay.pictureAppIsDesktop,
              let appId = screenPlay.pictureAppId,
              appId != ScreenDecisions.desktopAppId else { return false }
        return true
    }

    private var closeConfirmTitle: String {
        words.closeAppConfirmTitle(screenPlay.pictureAppName ?? words.appStillRunning)
    }

    private var soundBadgeTitle: String {
        screenPlay.pictureAudioState == .soundElsewhere ? words.soundElsewhere : words.soundMutedBadge
    }

    private var telemetryButtonTitle: String {
        switch screenPlay.pictureTelemetryHudMode {
        case .off: words.telemetry
        case .compact: [words.telemetry, words.telemetryCompact].joined(separator: lineSeparator)
        case .full: [words.telemetry, words.telemetryFull].joined(separator: lineSeparator)
        }
    }

    private func focusLeaveStream() {
        focusedItem = .leaveStream
    }

    private func selectSwitchApp(_ appId: String) {
        showSwitchAppStrip = false
        actions.switchApp(appId)
    }
}
