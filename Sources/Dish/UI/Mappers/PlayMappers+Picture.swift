// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// One choice in the Play pill's `Controls` submenu over a live PC picture.
struct PlayPillControlOption: Equatable, Identifiable {
    let screen: PlayScreen
    let title: String
    let symbol: String
    let selected: Bool

    var id: PlayScreen {
        screen
    }
}

/// Pure UI state for the Play pill's menu over a live PC picture (D-91).
struct PlayPillMenuState: Equatable {
    let menuLabel: String
    let controlsTitle: String
    let controls: [PlayPillControlOption]
    let soundTitle: String
    let soundSymbol: String
    let soundIsOn: Bool
    let soundDisabled: Bool
    let soundDisabledDetail: String?
    let pictureStatsTitle: String?
    let closeAppConfirm: CloseAppConfirmState?
}

/// Active PC picture ground + auto-hiding pill chrome on `PlayCover` (D-91).
struct PictureCoverState: Equatable {
    let pcId: String
    let pcName: String
    let maxFps: Int
    let pillHidden: Bool
    let menu: PlayPillMenuState
}

func pictureCoverState(
    screenPlay: ScreenPlayFacts,
    activeScreen: PlayScreen,
    words: L10n
) -> PictureCoverState? {
    guard let pcId = screenPlay.activePicturePcId else { return nil }
    return PictureCoverState(
        pcId: pcId,
        pcName: screenPlay.activePicturePcName ?? pcId,
        maxFps: screenPlay.displayMaxFps,
        pillHidden: screenPlay.picturePillHidden,
        menu: playPillMenuState(screenPlay: screenPlay, activeScreen: activeScreen, words: words)
    )
}

private func playPillMenuState(
    screenPlay: ScreenPlayFacts,
    activeScreen: PlayScreen,
    words: L10n
) -> PlayPillMenuState {
    let controls = [PlayScreen.picture, .gamepad, .touchpad, .mouse].map { option in
        PlayPillControlOption(
            screen: option,
            title: playScreenTitle(option, words: words),
            symbol: playScreenSymbol(option),
            selected: option == activeScreen
        )
    }
    let statsText = pictureStatsLine(screenPlay.pictureStats, words: words)
    let closeConfirm = pictureCloseConfirm(screenPlay, words: words)
    let soundSymbol = !screenPlay.pictureSoundSupported
        ? DishSymbol.soundOff
        : (screenPlay.pictureSoundHere ? DishSymbol.soundActive : DishSymbol.soundIdle)
    return PlayPillMenuState(
        menuLabel: words.controlsLabel,
        controlsTitle: words.controlsLabel,
        controls: controls,
        soundTitle: words.soundHere,
        soundSymbol: soundSymbol,
        soundIsOn: screenPlay.pictureSoundHere,
        soundDisabled: !screenPlay.pictureSoundSupported,
        soundDisabledDetail: screenPlay.pictureSoundSupported ? nil : words.soundNotSupported,
        pictureStatsTitle: statsText.map { "\(words.pictureLabel): \($0)" },
        closeAppConfirm: closeConfirm
    )
}

private func pictureStatsLine(_ stats: ScreenStreamStats, words: L10n) -> String? {
    guard stats.hasPicture else { return nil }
    return words.pictureStats(width: stats.width, height: stats.height, fps: stats.fps, latencyMs: stats.latencyMs)
}

private func pictureCloseConfirm(_ screenPlay: ScreenPlayFacts, words: L10n) -> CloseAppConfirmState? {
    guard !screenPlay.pictureAppIsDesktop,
          let appId = screenPlay.pictureAppId,
          let appName = screenPlay.pictureAppName else { return nil }
    return closeAppConfirmState(appId: appId, appName: appName, pictureFollowsApp: true, words: words)
}

/// Selects the active pill over a live PC picture (priority picture status first,
/// falling back to the PC's name or bound session pill when all is well).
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
