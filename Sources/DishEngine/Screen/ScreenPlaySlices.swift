// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Narrow slice #1 (`IOS-B3`): Home Play cards, PC detail screen section, and
/// tvOS Top Shelf snapshot. Never observes `clockNow` or `PlayOverlayController`.
package struct HomePlayCardsFacts: Equatable {
    package var pcs: [PcScreenFact]
    package var moonlightAppsByPc: [String: [ScreenAppDto]]

    package init(
        pcs: [PcScreenFact] = [],
        moonlightAppsByPc: [String: [ScreenAppDto]] = [:]
    ) {
        self.pcs = pcs
        self.moonlightAppsByPc = moonlightAppsByPc
    }
}

/// Narrow slice #2 (`IOS-B3`): Active picture session identity, video/audio
/// capabilities, and resolved quick settings (excludes overlay stack churn).
package struct ActivePictureFacts: Equatable {
    package var pcId: String?
    package var pcName: String?
    package var appId: String?
    package var appName: String?
    package var appIsDesktop: Bool
    package var isSatellite: Bool
    package var stats: ScreenStreamStats
    package var displayMaxFps: Int
    package var displayMetrics: ScreenDisplayMetrics
    package var sessionInputMode: SessionInputMode
    package var desktopTouchStyle: DesktopTouchStyle
    package var quickSettings: StreamQuickSettings
    package var capabilityGate: StreamCapabilityGate?
    package var telemetryHudEnabled: Bool
    package var telemetryHudMode: TelemetryHudMode
    package var audioState: TelemetryAudioState

    package init(
        pcId: String? = nil,
        pcName: String? = nil,
        appId: String? = nil,
        appName: String? = nil,
        appIsDesktop: Bool = false,
        isSatellite: Bool = true,
        stats: ScreenStreamStats = ScreenStreamStats(),
        displayMaxFps: Int = 60,
        displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
        sessionInputMode: SessionInputMode = .game,
        desktopTouchStyle: DesktopTouchStyle = .trackpad,
        quickSettings: StreamQuickSettings = .defaults,
        capabilityGate: StreamCapabilityGate? = nil,
        telemetryHudEnabled: Bool = false,
        telemetryHudMode: TelemetryHudMode = .off,
        audioState: TelemetryAudioState = .soundOff
    ) {
        self.pcId = pcId
        self.pcName = pcName
        self.appId = appId
        self.appName = appName
        self.appIsDesktop = appIsDesktop
        self.isSatellite = isSatellite
        self.stats = stats
        self.displayMaxFps = displayMaxFps
        self.displayMetrics = displayMetrics
        self.sessionInputMode = sessionInputMode
        self.desktopTouchStyle = desktopTouchStyle
        self.quickSettings = quickSettings
        self.capabilityGate = capabilityGate
        self.telemetryHudEnabled = telemetryHudEnabled
        self.telemetryHudMode = telemetryHudMode
        self.audioState = audioState
    }

    package init(from facts: ScreenPlayFacts) {
        self.init(
            pcId: facts.activePicturePcId,
            pcName: facts.activePicturePcName,
            appId: facts.pictureAppId,
            appName: facts.pictureAppName,
            appIsDesktop: facts.pictureAppIsDesktop,
            isSatellite: facts.pictureIsSatellite,
            stats: facts.pictureStats,
            displayMaxFps: facts.displayMaxFps,
            displayMetrics: facts.displayMetrics,
            sessionInputMode: facts.pictureSessionInputMode,
            desktopTouchStyle: facts.pictureDesktopTouchStyle,
            quickSettings: facts.pictureQuickSettings,
            capabilityGate: facts.pictureCapabilityGate,
            telemetryHudEnabled: facts.pictureTelemetryHudEnabled,
            telemetryHudMode: facts.pictureTelemetryHudMode,
            audioState: facts.pictureAudioState
        )
    }
}

/// Narrow slice #3 (`IOS-B3`): Play command overlay stack, banners, and sheet
/// state observed strictly by the Play surface overlay chrome.
package struct PlayOverlayFacts: Equatable {
    package var isOverlayVisible: Bool
    package var stack: PlayOverlayStack
    package var status: PicturePillStatus?
    package var stillRunningAppId: String?
    package var stillRunningAppName: String?
    package var soundHere: Bool
    package var soundSupported: Bool
    package var apps: [ScreenAppDto]
    package var hasLiveSessionOverrides: Bool
    package var hasLiveVideoOverrides: Bool
    package var hasLiveAudioOverrides: Bool
    package var diagnosticFix: StreamDiagnosticFix?
    package var audioStreamFacts: AudioStreamFacts
    package var multiStreamFacts: MultiStreamFacts

    package init(
        isOverlayVisible: Bool = false,
        stack: PlayOverlayStack = PlayOverlayStack(),
        status: PicturePillStatus? = nil,
        stillRunningAppId: String? = nil,
        stillRunningAppName: String? = nil,
        soundHere: Bool = false,
        soundSupported: Bool = false,
        apps: [ScreenAppDto] = [],
        hasLiveSessionOverrides: Bool = false,
        hasLiveVideoOverrides: Bool = false,
        hasLiveAudioOverrides: Bool = false,
        diagnosticFix: StreamDiagnosticFix? = nil,
        audioStreamFacts: AudioStreamFacts = AudioStreamFacts(),
        multiStreamFacts: MultiStreamFacts = MultiStreamFacts()
    ) {
        self.isOverlayVisible = isOverlayVisible
        self.stack = stack
        self.status = status
        self.stillRunningAppId = stillRunningAppId
        self.stillRunningAppName = stillRunningAppName
        self.soundHere = soundHere
        self.soundSupported = soundSupported
        self.apps = apps
        self.hasLiveSessionOverrides = hasLiveSessionOverrides
        self.hasLiveVideoOverrides = hasLiveVideoOverrides
        self.hasLiveAudioOverrides = hasLiveAudioOverrides
        self.diagnosticFix = diagnosticFix
        self.audioStreamFacts = audioStreamFacts
        self.multiStreamFacts = multiStreamFacts
    }

    package init(from facts: ScreenPlayFacts) {
        self.init(
            isOverlayVisible: facts.pictureOverlayVisible,
            stack: facts.picturePlayOverlayStack,
            status: facts.pictureStatus,
            stillRunningAppId: facts.pictureStillRunningAppId,
            stillRunningAppName: facts.pictureStillRunningAppName,
            soundHere: facts.pictureSoundHere,
            soundSupported: facts.pictureSoundSupported,
            apps: facts.pictureApps,
            hasLiveSessionOverrides: facts.pictureHasLiveSessionOverrides,
            hasLiveVideoOverrides: facts.pictureHasLiveVideoOverrides,
            hasLiveAudioOverrides: facts.pictureHasLiveAudioOverrides,
            diagnosticFix: facts.pictureDiagnosticFix,
            audioStreamFacts: facts.pictureAudioStreamFacts,
            multiStreamFacts: facts.pictureMultiStreamFacts
        )
    }
}
