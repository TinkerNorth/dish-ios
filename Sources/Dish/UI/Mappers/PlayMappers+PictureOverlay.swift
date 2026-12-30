// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Sound button & top-bar warning badge values grouped for `PictureOverlayState`.
struct PictureOverlaySoundState: Equatable {
    let title: String
    let symbol: String
    let disabled: Bool
    let fill: Color
    let ink: Color
    let audioStreamTitle: String
    let topBadge: PictureTopSoundBadge?
}

/// Modal sheet states anchored to `PictureCommandOverlay`.
struct PictureOverlaySheetsState: Equatable {
    let quickSettings: StreamQuickSettingsState
    let audioStreamFacts: AudioStreamFacts
    let audioStreamSheet: PlayAudioStreamSheetState
    let destinationSheet: PlayDestinationSheetState
    let rosterSheet: StreamRosterSheetState
    let rosterPanicMuted: Bool
}

/// Input mode & controls bar values grouped for `PictureOverlayState`.
struct PictureOverlayControlsState: Equatable {
    let inputModeTitle: String
    let inputModeSymbol: String
    let isDesktopMode: Bool
    let inputModeFill: Color
    let inputModeInk: Color
    let keyboardTitle: String
    let customizeTitle: String
    let qualityTitle: String
    let switchAppTitle: String
    let switchableApps: [PictureSwitchAppItem]
    let controlsTitle: String
    let controls: [PlayPillControlOption]
    let controlModes: [PlayControlModeOption]
    let arrangeTitle: String?
}

/// D-96 + D-99 + D-101 + D-105..D-108 2-row translucent Command Overlay over a live PC picture.
struct PictureOverlayState: Equatable {
    let pcId: String
    let title: String
    let dismissTitle: String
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
    let moveScreenTitle: String?
    let playOverlayStack: PlayOverlayStack
    let sound: PictureOverlaySoundState
    let controlsGroup: PictureOverlayControlsState
    let sheets: PictureOverlaySheetsState

    var isArranging: Bool {
        playOverlayStack.activeSubmenu == .arrange
    }

    var isKeyboardVisible: Bool {
        playOverlayStack.activeSubmenu == .keyboard
    }

    var topSoundBadge: PictureTopSoundBadge? {
        sound.topBadge
    }

    var soundTitle: String {
        sound.title
    }

    var soundSymbol: String {
        sound.symbol
    }

    var soundDisabled: Bool {
        sound.disabled
    }

    var soundFill: Color {
        sound.fill
    }

    var soundInk: Color {
        sound.ink
    }

    var audioStreamTitle: String {
        sound.audioStreamTitle
    }

    var inputModeTitle: String {
        controlsGroup.inputModeTitle
    }

    var inputModeSymbol: String {
        controlsGroup.inputModeSymbol
    }

    var isDesktopMode: Bool {
        controlsGroup.isDesktopMode
    }

    var inputModeFill: Color {
        controlsGroup.inputModeFill
    }

    var inputModeInk: Color {
        controlsGroup.inputModeInk
    }

    var keyboardTitle: String {
        controlsGroup.keyboardTitle
    }

    var customizeTitle: String {
        controlsGroup.customizeTitle
    }

    var qualityTitle: String {
        controlsGroup.qualityTitle
    }

    var switchAppTitle: String {
        controlsGroup.switchAppTitle
    }

    var switchableApps: [PictureSwitchAppItem] {
        controlsGroup.switchableApps
    }

    var controlsTitle: String {
        controlsGroup.controlsTitle
    }

    var controls: [PlayPillControlOption] {
        controlsGroup.controls
    }

    var controlModes: [PlayControlModeOption] {
        controlsGroup.controlModes
    }

    var arrangeTitle: String? {
        controlsGroup.arrangeTitle
    }

    var quickSettings: StreamQuickSettingsState {
        sheets.quickSettings
    }

    var audioStreamFacts: AudioStreamFacts {
        sheets.audioStreamFacts
    }

    var audioStreamSheet: PlayAudioStreamSheetState {
        sheets.audioStreamSheet
    }

    var destinationSheet: PlayDestinationSheetState {
        sheets.destinationSheet
    }

    var rosterSheet: StreamRosterSheetState {
        sheets.rosterSheet
    }

    var rosterPanicMuted: Bool {
        sheets.rosterPanicMuted
    }
}

func pictureOverlayState(
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    pcId: String,
    pcName: String,
    activeScreen: PlayScreen,
    controlMode: PlayControlMode,
    words: L10n
) -> PictureOverlayState {
    let title = pictureOverlayTitle(appName: picture.appName, pcName: pcName)
    let closeConfirm = pictureCloseConfirm(picture: picture, overlay: overlay, words: words)
    let closeHint = closeConfirm.flatMap { _ in picture.appName.map(words.closesAppOnPcHint) } ?? ""
    let telemetryOn = picture.telemetryHudEnabled
    let multi = pictureMultiStreamOverlayBadges(overlay.multiStreamFacts, words: words)
    return PictureOverlayState(
        pcId: pcId,
        title: title,
        dismissTitle: words.dismissAction,
        inputPolicyBadgeTitle: multi.policyTitle,
        inputPolicyBadgeTone: multi.policyTone,
        viewersBadgeTitle: multi.viewersTitle,
        resumeTitle: words.resumeAction,
        leaveStreamTitle: words.leaveStreamAction,
        leaveStreamHint: words.leaveStreamHint,
        closeAppConfirm: closeConfirm,
        closeAppHint: closeHint,
        telemetryTitle: words.telemetry,
        telemetryOn: telemetryOn,
        telemetryFill: telemetryOn ? DishTheme.primaryFill : DishTheme.surfaceDim,
        telemetryInk: telemetryOn ? DishTheme.onPrimaryFill : DishTheme.onSurface,
        moveScreenTitle: picture.isSatellite ? words.moveScreenAction : nil,
        playOverlayStack: overlay.stack,
        sound: pictureOverlaySound(picture: picture, overlay: overlay, words: words),
        controlsGroup: pictureOverlayControlsGroup(
            picture: picture,
            overlay: overlay,
            activeScreen: activeScreen,
            controlMode: controlMode,
            words: words
        ),
        sheets: pictureOverlaySheets(picture: picture, overlay: overlay, pcId: pcId, words: words)
    )
}

private func pictureOverlayControlsGroup(
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    activeScreen: PlayScreen,
    controlMode: PlayControlMode,
    words: L10n
) -> PictureOverlayControlsState {
    let isDesktop = picture.sessionInputMode == .desktop
    return PictureOverlayControlsState(
        inputModeTitle: isDesktop ? words.desktopMode : words.gameMode,
        inputModeSymbol: DishSymbol.desktopMode,
        isDesktopMode: isDesktop,
        inputModeFill: isDesktop ? DishTheme.primaryFill : DishTheme.surfaceDim,
        inputModeInk: isDesktop ? DishTheme.onPrimaryFill : DishTheme.onSurface,
        keyboardTitle: words.keyboardLabel,
        customizeTitle: words.customizeControlsAction,
        qualityTitle: words.videoStreamTitle,
        switchAppTitle: words.switchAppAction,
        switchableApps: pictureSwitchableApps(overlay.apps, currentAppId: picture.appId),
        controlsTitle: words.controlsLabel,
        controls: pictureOverlayControls(activeScreen: activeScreen, words: words),
        controlModes: pictureControlModeOptions(selected: controlMode, words: words),
        arrangeTitle: (activeScreen == .gamepad || controlMode.showsGamepad) ? words.arrangeControls : nil
    )
}

private func pictureOverlaySheets(
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    pcId: String,
    words: L10n
) -> PictureOverlaySheetsState {
    PictureOverlaySheetsState(
        quickSettings: pictureQuickSettingsState(picture: picture, overlay: overlay, words: words),
        audioStreamFacts: overlay.audioStreamFacts,
        audioStreamSheet: playAudioStreamSheetState(
            facts: overlay.audioStreamFacts,
            settings: picture.quickSettings,
            hasLiveOverrides: overlay.hasLiveAudioOverrides,
            canSaveForGame: !picture.appIsDesktop && picture.appId != nil,
            words: words
        ),
        destinationSheet: playDestinationSheetState(destination: overlay.destination, pcId: pcId, words: words),
        rosterSheet: streamRosterSheetState(facts: overlay.multiStreamFacts, words: words),
        rosterPanicMuted: overlay.multiStreamFacts.panicMuted
    )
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
    let viewerCount = max(multi.activeViewerCount, max(multi.activeStreams, multi.roster.count))
    let viewersLabel = viewerCount == 1 ? words.singleViewerCount : words.viewersCount(viewerCount)
    let viewersTitle: String? = (multi.enabled && (multi.isAdmin || viewerCount > 1))
        ? viewersLabel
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

private func pictureQuickSettingsState(
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    words: L10n
) -> StreamQuickSettingsState {
    streamQuickSettingsState(
        current: picture.quickSettings,
        display: picture.displayMetrics,
        capabilities: picture.capabilityGate,
        isLiveSession: true,
        hasLiveOverrides: overlay.hasLiveVideoOverrides,
        canSaveForGame: !picture.appIsDesktop && picture.appId != nil,
        isSatellite: picture.isSatellite,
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

private func pictureSwitchableApps(_ apps: [ScreenAppDto], currentAppId: String?) -> [PictureSwitchAppItem] {
    apps.map { app in
        PictureSwitchAppItem(
            id: app.id,
            name: app.name.isEmpty ? app.id : app.name,
            isCurrent: app.id == currentAppId,
            isRunning: app.running
        )
    }
}

private func pictureOverlaySound(
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    words: L10n
) -> PictureOverlaySoundState {
    let supported = overlay.soundSupported
    let here = overlay.soundHere
    let title = !supported ? words.soundNotSupported : (here ? words.muteAction : words.unmuteAction)
    let symbol = !supported ? DishSymbol.soundOff : (here ? DishSymbol.soundActive : DishSymbol.soundOff)
    return PictureOverlaySoundState(
        title: title,
        symbol: symbol,
        disabled: !supported,
        fill: supported && here ? DishTheme.primaryFill : DishTheme.surfaceDim,
        ink: !supported ? DishTheme.disabled : (here ? DishTheme.onPrimaryFill : DishTheme.onSurface),
        audioStreamTitle: words.audioStreamTitle,
        topBadge: pictureOverlayTopSoundBadge(supported: supported, here: here, audioState: picture.audioState, words: words)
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

private func pictureCloseConfirm(
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    words: L10n
) -> CloseAppConfirmState? {
    guard !picture.appIsDesktop,
          let appId = picture.appId,
          appId != ScreenDecisions.desktopAppId,
          let appName = picture.appName else { return nil }
    return closeAppConfirmState(
        appId: appId,
        appName: appName,
        pictureFollowsApp: true,
        activeViewerCount: overlay.multiStreamFacts.activeViewerCount,
        words: words
    )
}
