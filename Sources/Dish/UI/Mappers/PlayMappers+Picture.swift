// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// One choice in the D-96 Command Overlay's `Controls` menu over a live PC picture.
struct PlayPillControlOption: Equatable, Identifiable {
    let screen: PlayScreen
    let title: String
    let symbol: String
    let selected: Bool

    var id: PlayScreen {
        screen
    }
}

/// D-96 priority-ordered transient non-blocking status banner shown top-center
/// strictly for abnormal or in-flight conditions over a live PC picture.
struct PictureBannerState: Equatable {
    let text: String
    let mark: StatusMark
    let textColor: Color
    /// Non-nil only for `stillRunning` after the 8 s graceful close wait.
    let forceCloseConfirm: CloseAppConfirmState?
    let dismissTitle: String?

    var allowsHitTesting: Bool {
        forceCloseConfirm != nil || dismissTitle != nil
    }
}

/// True when any modal sheet, dialog, or popover anchored to the D-96 command
/// overlay is open and must pause the 4 s inactivity auto-dismiss timer.
func pictureOverlayModalOpen(closingDialog: Bool, controlsOpen: Bool) -> Bool {
    closingDialog || controlsOpen
}

/// One selectable app item in the Command Overlay's `Switch app` strip (`D-99`).
struct PictureSwitchAppItem: Equatable, Identifiable {
    let id: String
    let name: String
    let isCurrent: Bool
    let isRunning: Bool
}

/// Top-bar muted / sound-elsewhere quick-unmute badge (`D-101`).
struct PictureTopSoundBadge: Equatable {
    let title: String
    let symbol: String
}

/// One choice in the D-108 5-mode Control Bar over live PC video.
struct PlayControlModeOption: Equatable, Identifiable {
    let mode: PlayControlMode
    let title: String
    let symbol: String
    let selected: Bool
    let fill: Color
    let ink: Color

    var id: PlayControlMode {
        mode
    }
}

/// D-96 + D-99 + D-101 + D-105..D-108 2-row translucent Command Overlay over a live PC picture.
struct PictureOverlayState: Equatable {
    let pcId: String
    let title: String
    let dismissTitle: String
    let topSoundBadge: PictureTopSoundBadge?
    let inputPolicyBadgeTitle: String?
    let inputPolicyBadgeTone: ChipTone
    let viewersBadgeTitle: String?
    let resumeTitle: String
    let leaveStreamTitle: String
    let leaveStreamHint: String
    let closeAppConfirm: CloseAppConfirmState?
    let closeAppHint: String
    let telemetryTitle: String
    let telemetryOn: Bool
    let telemetryFill: Color
    let telemetryInk: Color
    let soundTitle: String
    let soundSymbol: String
    let soundDisabled: Bool
    let soundFill: Color
    let soundInk: Color
    let audioStreamTitle: String
    let moveScreenTitle: String?
    let inputModeTitle: String
    let inputModeSymbol: String
    let isDesktopMode: Bool
    let inputModeFill: Color
    let inputModeInk: Color
    let keyboardTitle: String
    let customizeTitle: String
    let qualityTitle: String
    let quickSettings: StreamQuickSettingsState
    let switchAppTitle: String
    let switchableApps: [PictureSwitchAppItem]
    let controlsTitle: String
    let controls: [PlayPillControlOption]
    let controlModes: [PlayControlModeOption]
    let arrangeTitle: String?
    let audioStreamFacts: AudioStreamFacts
    let audioStreamSheet: PlayAudioStreamSheetState
    let destinationSheet: PlayDestinationSheetState
    let rosterSheet: StreamRosterSheetState
    let rosterPanicMuted: Bool
}

/// Active PC picture ground + D-96..D-108 overlay, 5-mode touch & HUD state on `PlayCover`.
struct PictureCoverState: Equatable {
    let pcId: String
    let pcName: String
    let maxFps: Int
    let controlMode: PlayControlMode
    let overlayVisible: Bool
    let telemetryHudEnabled: Bool
    let telemetryHudMode: TelemetryHudMode
    let telemetryAudioState: TelemetryAudioState
    let telemetryCondensed: Bool
    let telemetryTopOffset: CGFloat
    let showsSummonHandle: Bool
    let summonHandleLabel: String
    let showsQuickPill: Bool
    let quickPillLabel: String
    let desktopOverlay: DesktopOverlayState?
    let showsGamepadOverlay: Bool
    let diagnosticBanner: PictureDiagnosticBannerState?
    let banner: PictureBannerState?
    let overlay: PictureOverlayState

    /// Compatibility alias reflecting overlay visibility.
    var pillHidden: Bool {
        !overlayVisible
    }
}

func pictureCoverState(
    screenPlay: ScreenPlayFacts,
    activeScreen: PlayScreen,
    controlMode: PlayControlMode? = nil,
    window: WindowFacts = .phone,
    words: L10n = .app
) -> PictureCoverState? {
    guard let pcId = screenPlay.activePicturePcId else { return nil }
    let pcName = screenPlay.activePicturePcName ?? pcId
    let overlayVisible = screenPlay.pictureOverlayVisible
    let isDesktop = screenPlay.pictureSessionInputMode == .desktop
    let resolvedMode = resolvePictureControlMode(screenPlay: screenPlay, activeScreen: activeScreen, override: controlMode)
    let isTouchLayer = activeScreen != .picture || resolvedMode != .none
    let touchStyle: DesktopTouchStyle = resolvedMode == .directTouch ? .directTouch : .trackpad
    let showsTouchSurface = resolvedMode.showsTouchpadOrMouse
    let videoDims = resolvedPictureVideoDims(screenPlay: screenPlay, pcId: pcId)
    let condensed = isTelemetryCondensed(screenPlay: screenPlay, window: window)
    return PictureCoverState(
        pcId: pcId,
        pcName: pcName,
        maxFps: screenPlay.displayMaxFps,
        controlMode: resolvedMode,
        overlayVisible: overlayVisible,
        telemetryHudEnabled: screenPlay.pictureTelemetryHudEnabled,
        telemetryHudMode: screenPlay.pictureTelemetryHudMode,
        telemetryAudioState: screenPlay.pictureAudioState,
        telemetryCondensed: condensed,
        telemetryTopOffset: overlayVisible ? DishSize.telemetryHudOverlayOffset : 0,
        showsSummonHandle: (isTouchLayer || isDesktop) && !overlayVisible,
        summonHandleLabel: words.showOverlayControls,
        showsQuickPill: !overlayVisible,
        quickPillLabel: words.quickControlsMenuLabel,
        desktopOverlay: showsTouchSurface
            ? desktopOverlayState(touchStyle: touchStyle, videoWidth: videoDims.width, videoHeight: videoDims.height, words: words)
            : nil,
        showsGamepadOverlay: resolvedMode.showsGamepad,
        diagnosticBanner: pictureDiagnosticBannerState(screenPlay.pictureDiagnosticFix, words: words),
        banner: pictureBannerState(screenPlay: screenPlay, words: words),
        overlay: pictureOverlayState(
            screenPlay: screenPlay,
            pcId: pcId,
            pcName: pcName,
            activeScreen: activeScreen,
            controlMode: resolvedMode,
            words: words
        )
    )
}

func pictureBannerState(screenPlay: ScreenPlayFacts, words: L10n = .app) -> PictureBannerState? {
    guard let status = screenPlay.pictureStatus else { return nil }
    switch status {
    case .starting:
        return simpleBanner(words.screenStarting, mark: .busy, color: DishTheme.onSurface)
    case .applying:
        return simpleBanner(words.applyingStatus, mark: .busy, color: DishTheme.onSurface)
    case .switching:
        return simpleBanner(words.switchingStatus, mark: .busy, color: DishTheme.onSurface)
    case .stoppedResponding:
        return simpleBanner(words.stoppedResponding, mark: .triangle(DishTheme.warning), color: DishTheme.warning)
    case .screenNotAvailable:
        return simpleBanner(words.screenNotAvailable, mark: .triangle(DishTheme.warning), color: DishTheme.warning)
    case .closing:
        return simpleBanner(words.appClosing, mark: .busy, color: DishTheme.onSurface)
    case .stillRunning:
        return stillRunningBanner(screenPlay: screenPlay, words: words)
    case .couldntPlaySound:
        return simpleBanner(words.couldntPlayTheSound, mark: .ring(DishTheme.muted), color: DishTheme.muted)
    case .soundOff:
        return simpleBanner(words.soundOff, mark: .ring(DishTheme.muted), color: DishTheme.muted)
    }
}

private func simpleBanner(_ text: String, mark: StatusMark, color: Color) -> PictureBannerState {
    PictureBannerState(text: text, mark: mark, textColor: color, forceCloseConfirm: nil, dismissTitle: nil)
}

private func stillRunningBanner(screenPlay: ScreenPlayFacts, words: L10n) -> PictureBannerState {
    let appName = screenPlay.pictureStillRunningAppName ?? screenPlay.pictureAppName ?? words.appStillRunning
    let hasName = screenPlay.pictureStillRunningAppName != nil || screenPlay.pictureAppName != nil
    let text = hasName ? words.appIsStillRunning(appName) : words.appStillRunning
    let forceConfirm: CloseAppConfirmState? = if !screenPlay.pictureAppIsDesktop,
                                                 let appId = screenPlay.pictureStillRunningAppId ?? screenPlay.pictureAppId,
                                                 appId != ScreenDecisions.desktopAppId
    {
        forceCloseAppConfirmState(appId: appId, appName: appName, words: words)
    } else {
        nil
    }
    return PictureBannerState(
        text: text,
        mark: .triangle(DishTheme.warning),
        textColor: DishTheme.warning,
        forceCloseConfirm: forceConfirm,
        dismissTitle: words.dismissAction
    )
}

private func pictureOverlayState(
    screenPlay: ScreenPlayFacts,
    pcId: String,
    pcName: String,
    activeScreen: PlayScreen,
    controlMode: PlayControlMode,
    words: L10n
) -> PictureOverlayState {
    let title = pictureOverlayTitle(appName: screenPlay.pictureAppName, pcName: pcName)
    let closeConfirm = pictureCloseConfirm(screenPlay, words: words)
    let closeHint = closeConfirm.flatMap { _ in screenPlay.pictureAppName.map(words.closesAppOnPcHint) } ?? ""
    let telemetryOn = screenPlay.pictureTelemetryHudEnabled
    let sound = pictureOverlaySound(screenPlay, words: words)
    let isDesktop = screenPlay.pictureSessionInputMode == .desktop
    let multi = pictureMultiStreamOverlayBadges(screenPlay.pictureMultiStreamFacts, words: words)
    let audioSheet = playAudioStreamSheetState(
        facts: screenPlay.pictureAudioStreamFacts,
        settings: screenPlay.pictureQuickSettings,
        hasLiveOverrides: screenPlay.pictureHasLiveSessionOverrides,
        canSaveForGame: !screenPlay.pictureAppIsDesktop && screenPlay.pictureAppId != nil,
        words: words
    )
    let destSheet = playDestinationSheetState(pcs: screenPlay.pcs, pcId: pcId, words: words)
    let rosterSheet = streamRosterSheetState(facts: screenPlay.pictureMultiStreamFacts, words: words)
    return PictureOverlayState(
        pcId: pcId, title: title, dismissTitle: words.dismissAction, topSoundBadge: sound.topBadge,
        inputPolicyBadgeTitle: multi.policyTitle, inputPolicyBadgeTone: multi.policyTone,
        viewersBadgeTitle: multi.viewersTitle, resumeTitle: words.resumeAction,
        leaveStreamTitle: words.leaveStreamAction, leaveStreamHint: words.leaveStreamHint,
        closeAppConfirm: closeConfirm, closeAppHint: closeHint,
        telemetryTitle: words.telemetry, telemetryOn: telemetryOn,
        telemetryFill: telemetryOn ? DishTheme.primaryFill : DishTheme.surfaceDim,
        telemetryInk: telemetryOn ? DishTheme.onPrimaryFill : DishTheme.onSurface,
        soundTitle: sound.title, soundSymbol: sound.symbol, soundDisabled: sound.disabled,
        soundFill: sound.fill, soundInk: sound.ink, audioStreamTitle: words.audioStreamTitle,
        moveScreenTitle: screenPlay.pictureIsSatellite ? words.moveScreenAction : nil,
        inputModeTitle: isDesktop ? words.desktopMode : words.gameMode,
        inputModeSymbol: DishSymbol.desktopMode, isDesktopMode: isDesktop,
        inputModeFill: isDesktop ? DishTheme.primaryFill : DishTheme.surfaceDim,
        inputModeInk: isDesktop ? DishTheme.onPrimaryFill : DishTheme.onSurface,
        keyboardTitle: words.keyboardLabel, customizeTitle: words.customizeControlsAction,
        qualityTitle: words.streamQualityTitle, quickSettings: pictureQuickSettingsState(screenPlay, words: words),
        switchAppTitle: words.switchAppAction, switchableApps: pictureSwitchableApps(screenPlay),
        controlsTitle: words.controlsLabel, controls: pictureOverlayControls(activeScreen: activeScreen, words: words),
        controlModes: pictureControlModeOptions(selected: controlMode, words: words),
        arrangeTitle: (activeScreen == .gamepad || controlMode.showsGamepad) ? words.arrangeControls : nil,
        audioStreamFacts: screenPlay.pictureAudioStreamFacts,
        audioStreamSheet: audioSheet,
        destinationSheet: destSheet,
        rosterSheet: rosterSheet,
        rosterPanicMuted: screenPlay.pictureMultiStreamFacts.panicMuted
    )
}

private func resolvedPictureVideoDims(screenPlay: ScreenPlayFacts, pcId: String) -> (width: Int, height: Int) {
    if screenPlay.pictureStats.width > 0, screenPlay.pictureStats.height > 0 {
        return (screenPlay.pictureStats.width, screenPlay.pictureStats.height)
    }
    guard let video = screenPlay.pcs.first(where: { $0.id == pcId })?.state?.stream?.video,
          video.width > 0, video.height > 0 else { return (0, 0) }
    return (video.width, video.height)
}

private func resolvePictureControlMode(
    screenPlay: ScreenPlayFacts,
    activeScreen: PlayScreen,
    override: PlayControlMode?
) -> PlayControlMode {
    if let override {
        return override
    }
    if activeScreen == .gamepad {
        return .gamepad
    }
    guard screenPlay.pictureSessionInputMode == .desktop else { return .none }
    return screenPlay.pictureDesktopTouchStyle == .directTouch ? .directTouch : .trackpad
}

private func isTelemetryCondensed(screenPlay: ScreenPlayFacts, window: WindowFacts) -> Bool {
    screenPlay.pictureTelemetryHudMode == .compact || (window.width == .compact && window.shape == .portrait)
}

private func pictureOverlayTitle(appName: String?, pcName: String) -> String {
    if let appName, !appName.isEmpty {
        return [appName, pcName].joined(separator: lineSeparator)
    }
    return pcName
}

private func pictureMultiStreamOverlayBadges(
    _ multi: MultiStreamFacts,
    words: L10n
) -> (policyTitle: String?, policyTone: ChipTone, viewersTitle: String?) {
    let policyTitle = multi.enabled ? multi.myInputPolicy.map {
        inputPolicyLabel($0, pendingApproval: multi.myPendingApproval, words: words)
    } : nil
    let policyTone = multi.myInputPolicy.map {
        inputPolicyChipTone($0, pendingApproval: multi.myPendingApproval)
    } ?? .neutral
    let viewersTitle: String? = (multi.enabled && (multi.isAdmin || multi.roster.count > 1))
        ? words.viewersCount(max(multi.activeStreams, multi.roster.count))
        : nil
    return (policyTitle, policyTone, viewersTitle)
}

private func pictureControlModeOptions(selected: PlayControlMode, words: L10n) -> [PlayControlModeOption] {
    PlayControlMode.allCases.map { mode in
        let isSelected = mode == selected
        let title: String = switch mode {
        case .none: words.controlModeClean
        case .trackpad: words.trackpadStyle
        case .directTouch: words.directTouchStyle
        case .gamepad: words.controlModeGamepad
        case .hybrid: words.controlModeHybrid
        }
        let symbol: String = switch mode {
        case .none: DishSymbol.picture
        case .trackpad: DishSymbol.mouse
        case .directTouch: DishSymbol.directTouch
        case .gamepad: DishSymbol.controls
        case .hybrid: DishSymbol.hybridControls
        }
        return PlayControlModeOption(
            mode: mode,
            title: title,
            symbol: symbol,
            selected: isSelected,
            fill: isSelected ? DishTheme.primaryFill : DishTheme.surfaceDim,
            ink: isSelected ? DishTheme.onPrimaryFill : DishTheme.onSurface
        )
    }
}

private func pictureQuickSettingsState(_ screenPlay: ScreenPlayFacts, words: L10n) -> StreamQuickSettingsState {
    streamQuickSettingsState(
        current: screenPlay.pictureQuickSettings,
        display: screenPlay.displayMetrics,
        capabilities: screenPlay.pictureCapabilityGate,
        isLiveSession: true,
        hasLiveOverrides: screenPlay.pictureHasLiveSessionOverrides,
        canSaveForGame: !screenPlay.pictureAppIsDesktop && screenPlay.pictureAppId != nil,
        words: words
    )
}

private func pictureOverlayControls(activeScreen: PlayScreen, words: L10n) -> [PlayPillControlOption] {
    [PlayScreen.picture, .gamepad, .touchpad, .mouse].map { option in
        PlayPillControlOption(
            screen: option,
            title: playScreenTitle(option, words: words),
            symbol: playScreenSymbol(option),
            selected: option == activeScreen
        )
    }
}

private func pictureSwitchableApps(_ screenPlay: ScreenPlayFacts) -> [PictureSwitchAppItem] {
    screenPlay.pictureApps.map { app in
        PictureSwitchAppItem(
            id: app.id,
            name: app.name.isEmpty ? app.id : app.name,
            isCurrent: app.id == screenPlay.pictureAppId,
            isRunning: app.running
        )
    }
}

private struct PictureOverlaySoundValues {
    let title: String
    let symbol: String
    let disabled: Bool
    let fill: Color
    let ink: Color
    let topBadge: PictureTopSoundBadge?
}

private func pictureOverlaySound(_ screenPlay: ScreenPlayFacts, words: L10n) -> PictureOverlaySoundValues {
    let supported = screenPlay.pictureSoundSupported
    let here = screenPlay.pictureSoundHere
    let title = !supported ? words.soundNotSupported : (here ? words.muteAction : words.unmuteAction)
    let symbol = !supported ? DishSymbol.soundOff : (here ? DishSymbol.soundActive : DishSymbol.soundOff)
    return PictureOverlaySoundValues(
        title: title,
        symbol: symbol,
        disabled: !supported,
        fill: supported && here ? DishTheme.primaryFill : DishTheme.surfaceDim,
        ink: !supported ? DishTheme.disabled : (here ? DishTheme.onPrimaryFill : DishTheme.onSurface),
        topBadge: pictureOverlayTopSoundBadge(supported: supported, here: here, audioState: screenPlay.pictureAudioState, words: words)
    )
}

private func pictureOverlayTopSoundBadge(
    supported: Bool,
    here: Bool,
    audioState: TelemetryAudioState,
    words: L10n
) -> PictureTopSoundBadge? {
    guard supported, !here else { return nil }
    let title = audioState == .soundElsewhere ? words.soundElsewhere : words.soundMutedBadge
    return PictureTopSoundBadge(title: title, symbol: DishSymbol.soundOff)
}

private func pictureCloseConfirm(_ screenPlay: ScreenPlayFacts, words: L10n) -> CloseAppConfirmState? {
    guard !screenPlay.pictureAppIsDesktop,
          let appId = screenPlay.pictureAppId,
          appId != ScreenDecisions.desktopAppId,
          let appName = screenPlay.pictureAppName else { return nil }
    return closeAppConfirmState(appId: appId, appName: appName, pictureFollowsApp: true, words: words)
}

/// Selects the active pill over a controller-only PlayCover (no live picture)
/// or maps picture status for compatibility tests.
func effectivePlayPill(
    screenPlay: ScreenPlayFacts,
    session: SessionFact?,
    destination: DestinationFact? = nil,
    lowPower: LowPowerFact = .idle,
    words: L10n = .app
) -> PlayPillState? {
    guard let pcId = screenPlay.activePicturePcId else {
        return playPill(session, destination: destination, lowPower: lowPower, words: words)
    }
    let pcName = screenPlay.activePicturePcName ?? pcId
    if let status = screenPlay.pictureStatus {
        return pictureStatusPill(pcName: pcName, status: status, words: words)
    }
    if let sessionPill = playPill(session, destination: destination, lowPower: .idle, words: words) {
        return sessionPill
    }
    return PlayPillState(pcName: pcName, detail: "", mark: .dot(DishTheme.success), detailColor: DishTheme.muted)
}

private func pictureStatusPill(pcName: String, status: PicturePillStatus, words: L10n) -> PlayPillState {
    switch status {
    case .starting:
        PlayPillState(pcName: pcName, detail: words.screenStarting, mark: .busy, detailColor: DishTheme.muted)
    case .applying:
        PlayPillState(pcName: pcName, detail: words.applyingStatus, mark: .busy, detailColor: DishTheme.muted)
    case .switching:
        PlayPillState(pcName: pcName, detail: words.switchingStatus, mark: .busy, detailColor: DishTheme.muted)
    case .stoppedResponding:
        PlayPillState(pcName: pcName, detail: words.stoppedResponding, mark: .triangle(DishTheme.warning), detailColor: DishTheme.warning)
    case .screenNotAvailable:
        PlayPillState(pcName: pcName, detail: words.screenNotAvailable, mark: .triangle(DishTheme.warning), detailColor: DishTheme.warning)
    case .closing:
        PlayPillState(pcName: pcName, detail: words.appClosing, mark: .busy, detailColor: DishTheme.muted)
    case .stillRunning:
        PlayPillState(pcName: pcName, detail: words.appStillRunning, mark: .ring(DishTheme.muted), detailColor: DishTheme.muted)
    case .couldntPlaySound:
        PlayPillState(pcName: pcName, detail: words.couldntPlayTheSound, mark: .ring(DishTheme.muted), detailColor: DishTheme.muted)
    case .soundOff:
        PlayPillState(pcName: pcName, detail: words.soundOff, mark: .ring(DishTheme.muted), detailColor: DishTheme.muted)
    }
}
