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
    package let requestCloseApp: @MainActor (String) -> Void
    package let requestForceCloseApp: @MainActor (String) -> Void
    package let toggleInputMode: @MainActor () -> Void
    package let openKeyboard: @MainActor () -> Void
    package let toggleSwitchApp: @MainActor () -> Void
    package let switchApp: @MainActor (String) -> Void
    package let openAudioDrawer: @MainActor () -> Void
    package let openDestinationDrawer: @MainActor () -> Void
    package let openRosterDrawer: @MainActor () -> Void
    package let cycleTelemetry: @MainActor () -> Void
    package let openQuickSettings: @MainActor () -> Void
    package let noteInteraction: @MainActor () -> Void

    package init(
        resume: @escaping @MainActor () -> Void,
        leaveStream: @escaping @MainActor () -> Void,
        requestCloseApp: @escaping @MainActor (String) -> Void,
        requestForceCloseApp: @escaping @MainActor (String) -> Void = { _ in },
        toggleInputMode: @escaping @MainActor () -> Void,
        openKeyboard: @escaping @MainActor () -> Void = {},
        toggleSwitchApp: @escaping @MainActor () -> Void = {},
        switchApp: @escaping @MainActor (String) -> Void,
        openAudioDrawer: @escaping @MainActor () -> Void = {},
        openDestinationDrawer: @escaping @MainActor () -> Void = {},
        openRosterDrawer: @escaping @MainActor () -> Void = {},
        cycleTelemetry: @escaping @MainActor () -> Void,
        openQuickSettings: @escaping @MainActor () -> Void,
        noteInteraction: @escaping @MainActor () -> Void
    ) {
        self.resume = resume
        self.leaveStream = leaveStream
        self.requestCloseApp = requestCloseApp
        self.requestForceCloseApp = requestForceCloseApp
        self.toggleInputMode = toggleInputMode
        self.openKeyboard = openKeyboard
        self.toggleSwitchApp = toggleSwitchApp
        self.switchApp = switchApp
        self.openAudioDrawer = openAudioDrawer
        self.openDestinationDrawer = openDestinationDrawer
        self.openRosterDrawer = openRosterDrawer
        self.cycleTelemetry = cycleTelemetry
        self.openQuickSettings = openQuickSettings
        self.noteInteraction = noteInteraction
    }
}

/// Focus identifiers for `TVCommandOverlay` mapped 1:1 to `PlayOverlayControlID`
/// so closing any drawer restores focus squarely to its opener (`NAV-TVOS-2`).
package enum TVOverlayFocus: Hashable {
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

    package init(controlId: PlayOverlayControlID?) {
        switch controlId {
        case .resume: self = .resume
        case .closeApp: self = .closeApp
        case .inputMode: self = .inputMode
        case .keyboard: self = .keyboard
        case .switchApp: self = .switchApp
        case .moveScreen: self = .moveScreen
        case .viewers: self = .viewers
        case .sound: self = .sound
        case .telemetry: self = .telemetry
        case .quickSettings: self = .quickSettings
        case .leaveStream, .controls, nil: self = .leaveStream
        }
    }
}

/// D-96 / D-97 / D-110 / NAV-TVOS-2 / NAV-TVOS-3 translucent 10-foot Play Command
/// Overlay inside Apple TV's `90 × 60 pt` safe area. All submenus & confirmations
/// are owned by `PlayOverlayStack` in `TVPlayCover`.
package struct TVCommandOverlay: View {
    let screenPlay: ScreenPlayFacts
    let returnFocus: PlayOverlayControlID?
    let showSwitchAppStrip: Bool
    let isSubmenuOpen: Bool
    let actions: TVOverlayActions

    @FocusState private var focusedItem: TVOverlayFocus?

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
        .opacity(isSubmenuOpen ? 0.35 : 1)
        .allowsHitTesting(!isSubmenuOpen)
        .disabled(isSubmenuOpen)
        .onAppear(perform: restoreOverlayFocus)
        .onChange(of: isSubmenuOpen) { _, open in
            if !open {
                restoreOverlayFocus()
            }
        }
        .onChange(of: focusedItem) { _, _ in actions.noteInteraction() }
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
                primarySessionButtons
                modeAndDestinationButtons
                mediaAndSettingsButtons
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

    @ViewBuilder private var primarySessionButtons: some View {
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

        if let appId = closeableAppId {
            if isForceCloseEscalated {
                Button { actions.requestForceCloseApp(appId) } label: {
                    Label(words.forceCloseAction, systemImage: DishSymbol.closeApp)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .destructive, compact: true))
                .focused($focusedItem, equals: .closeApp)
                .accessibilityIdentifier("play.overlay.closeApp")
            } else {
                Button { actions.requestCloseApp(appId) } label: {
                    Label(words.closeAppAction, systemImage: DishSymbol.closeApp)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .destructive, compact: true))
                .focused($focusedItem, equals: .closeApp)
                .accessibilityIdentifier("play.overlay.closeApp")
            }
        }
    }

    @ViewBuilder private var modeAndDestinationButtons: some View {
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
            Button(action: actions.toggleSwitchApp) {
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
            let count = max(1, screenPlay.pictureMultiStreamFacts.activeViewerCount)
            let label = count == 1 ? words.singleViewerCount : words.viewersCount(count)
            Button(action: actions.openRosterDrawer) {
                Label(label, systemImage: DishSymbol.viewers)
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            .focused($focusedItem, equals: .viewers)
            .accessibilityIdentifier("play.overlay.viewers")
        }
    }

    @ViewBuilder private var mediaAndSettingsButtons: some View {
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
            Label(words.videoStreamTitle, systemImage: DishSymbol.quality)
        }
        .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
        .focused($focusedItem, equals: .quickSettings)
        .accessibilityIdentifier("play.overlay.quality")
    }

    private var switchAppStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s4) {
                ForEach(screenPlay.pictureApps, id: \.id) { app in
                    let isCurrent = app.id == screenPlay.pictureAppId
                    Button { actions.switchApp(app.id) } label: {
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

    private var closeableAppId: String? {
        guard !screenPlay.pictureAppIsDesktop,
              let appId = screenPlay.pictureAppId,
              appId != ScreenDecisions.desktopAppId else { return nil }
        return appId
    }

    private var isForceCloseEscalated: Bool {
        guard let appId = closeableAppId else { return false }
        return screenPlay.pictureStillRunningAppId == appId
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

    private func restoreOverlayFocus() {
        focusedItem = TVOverlayFocus(controlId: returnFocus)
    }
}
