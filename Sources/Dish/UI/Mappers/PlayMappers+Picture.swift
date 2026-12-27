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
}

/// D-96 opt-in Live Telemetry HUD (2 Hz tabular mono, top-left, non-interactive).
struct TelemetryHudState: Equatable {
    let lines: [String]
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

/// D-96 + D-99 + D-101 on-demand translucent Command Overlay over a live PC picture.
struct PictureOverlayState: Equatable {
    let title: String
    let dismissTitle: String
    let topSoundBadge: PictureTopSoundBadge?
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
    let inputModeTitle: String
    let inputModeSymbol: String
    let isDesktopMode: Bool
    let inputModeFill: Color
    let inputModeInk: Color
    let keyboardTitle: String
    let qualityTitle: String
    let quickSettings: StreamQuickSettingsState
    let switchAppTitle: String
    let switchableApps: [PictureSwitchAppItem]
    let controlsTitle: String
    let controls: [PlayPillControlOption]
    let arrangeTitle: String?
}

/// Active PC picture ground + D-96/D-99/D-101 overlay, Desktop Mode & HUD state on `PlayCover`.
struct PictureCoverState: Equatable {
    let pcId: String
    let pcName: String
    let maxFps: Int
    let overlayVisible: Bool
    let telemetryHudEnabled: Bool
    let telemetryHudMode: TelemetryHudMode
    let telemetryAudioState: TelemetryAudioState
    let telemetryCondensed: Bool
    let telemetryTopOffset: CGFloat
    let showsSummonHandle: Bool
    let summonHandleLabel: String
    let desktopOverlay: DesktopOverlayState?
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
    window: WindowFacts = .phone,
    words: L10n = .app
) -> PictureCoverState? {
    guard let pcId = screenPlay.activePicturePcId else { return nil }
    let pcName = screenPlay.activePicturePcName ?? pcId
    let overlayVisible = screenPlay.pictureOverlayVisible
    let isTouchLayer = activeScreen != .picture
    let isPhonePortrait = window.width == .compact && window.shape == .portrait
    let isDesktop = screenPlay.pictureSessionInputMode == .desktop
    return PictureCoverState(
        pcId: pcId,
        pcName: pcName,
        maxFps: screenPlay.displayMaxFps,
        overlayVisible: overlayVisible,
        telemetryHudEnabled: screenPlay.pictureTelemetryHudEnabled,
        telemetryHudMode: screenPlay.pictureTelemetryHudMode,
        telemetryAudioState: screenPlay.pictureAudioState,
        telemetryCondensed: isPhonePortrait || screenPlay.pictureTelemetryHudMode == .compact,
        telemetryTopOffset: overlayVisible ? DishSize.telemetryHudOverlayOffset : 0,
        showsSummonHandle: (isTouchLayer || isDesktop) && !overlayVisible,
        summonHandleLabel: words.showOverlayControls,
        desktopOverlay: (isDesktop && activeScreen == .picture)
            ? desktopOverlayState(touchStyle: screenPlay.pictureDesktopTouchStyle, words: words)
            : nil,
        diagnosticBanner: pictureDiagnosticBannerState(screenPlay.pictureDiagnosticFix, words: words),
        banner: pictureBannerState(screenPlay: screenPlay, words: words),
        overlay: pictureOverlayState(screenPlay: screenPlay, pcName: pcName, activeScreen: activeScreen, words: words)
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
    pcName: String,
    activeScreen: PlayScreen,
    words: L10n
) -> PictureOverlayState {
    let title: String = if let appName = screenPlay.pictureAppName, !appName.isEmpty {
        [appName, pcName].joined(separator: lineSeparator)
    } else {
        pcName
    }
    let closeConfirm = pictureCloseConfirm(screenPlay, words: words)
    let closeHint = closeConfirm.flatMap { _ in screenPlay.pictureAppName.map(words.closesAppOnPcHint) } ?? ""
    let telemetryOn = screenPlay.pictureTelemetryHudEnabled
    let sound = pictureOverlaySound(screenPlay, words: words)
    let isDesktop = screenPlay.pictureSessionInputMode == .desktop
    return PictureOverlayState(
        title: title,
        dismissTitle: words.dismissAction,
        topSoundBadge: sound.topBadge,
        resumeTitle: words.resumeAction,
        leaveStreamTitle: words.leaveStreamAction,
        leaveStreamHint: words.leaveStreamHint,
        closeAppConfirm: closeConfirm,
        closeAppHint: closeHint,
        telemetryTitle: words.telemetry,
        telemetryOn: telemetryOn,
        telemetryFill: telemetryOn ? DishTheme.primaryFill : DishTheme.surfaceDim,
        telemetryInk: telemetryOn ? DishTheme.onPrimaryFill : DishTheme.onSurface,
        soundTitle: sound.title,
        soundSymbol: sound.symbol,
        soundDisabled: sound.disabled,
        soundFill: sound.fill,
        soundInk: sound.ink,
        inputModeTitle: isDesktop ? words.desktopMode : words.gameMode,
        inputModeSymbol: DishSymbol.desktopMode,
        isDesktopMode: isDesktop,
        inputModeFill: isDesktop ? DishTheme.primaryFill : DishTheme.surfaceDim,
        inputModeInk: isDesktop ? DishTheme.onPrimaryFill : DishTheme.onSurface,
        keyboardTitle: words.keyboardLabel,
        qualityTitle: words.streamQualityTitle,
        quickSettings: pictureQuickSettingsState(screenPlay, words: words),
        switchAppTitle: words.switchAppAction,
        switchableApps: pictureSwitchableApps(screenPlay),
        controlsTitle: words.controlsLabel,
        controls: pictureOverlayControls(activeScreen: activeScreen, words: words),
        arrangeTitle: activeScreen == .gamepad ? words.arrangeControls : nil
    )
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
    let topBadge: PictureTopSoundBadge? = if supported, !here {
        PictureTopSoundBadge(
            title: screenPlay.pictureAudioState == .soundElsewhere ? words.soundElsewhere : words.soundMutedBadge,
            symbol: DishSymbol.soundOff
        )
    } else {
        nil
    }
    return PictureOverlaySoundValues(
        title: title,
        symbol: symbol,
        disabled: !supported,
        fill: supported && here ? DishTheme.primaryFill : DishTheme.surfaceDim,
        ink: !supported ? DishTheme.disabled : (here ? DishTheme.onPrimaryFill : DishTheme.onSurface),
        topBadge: topBadge
    )
}

private func pictureCloseConfirm(_ screenPlay: ScreenPlayFacts, words: L10n) -> CloseAppConfirmState? {
    guard !screenPlay.pictureAppIsDesktop,
          let appId = screenPlay.pictureAppId,
          appId != ScreenDecisions.desktopAppId,
          let appName = screenPlay.pictureAppName else { return nil }
    return closeAppConfirmState(appId: appId, appName: appName, pictureFollowsApp: true, words: words)
}

/// Formats the D-96 Live Telemetry HUD (4 lines in landscape/iPad; 2 condensed
/// lines in phone portrait) from 2 Hz stream telemetry.
func telemetryHudState(
    stats: ScreenStreamStats,
    audioState: TelemetryAudioState,
    condensed: Bool = false,
    locale: Locale = .current,
    words: L10n = .app
) -> TelemetryHudState? {
    guard stats.hasPicture, stats.width > 0, stats.height > 0 else { return nil }
    let resFps = ["\(stats.width)×\(stats.height)", words.framesPerSecond(stats.fps)].joined(separator: lineSeparator)
    let codec = telemetryCodecText(stats.codec)
    let strategy = telemetryStrategyText(stats.captureStrategy, words: words)
    let codecLine = [codec, strategy].compactMap(\.self).joined(separator: lineSeparator)
    let latencyParts = telemetryLatencyParts(stats, words: words)
    let bitrateMbps = telemetryDecimal(Double(stats.bitsPerSecond) / 1_000_000.0, locale: locale)
    let lossStr = telemetryDecimal(stats.lossPercent, locale: locale)
    let bitrateText = stats.bitsPerSecond > 0 ? words.telemetryMbps(bitrateMbps) : nil
    let lossText = words.telemetryLossPercent(lossStr)
    let audioText = telemetryAudioText(audioState, words: words)

    if condensed {
        let line1 = [resFps, codec].compactMap(\.self).joined(separator: lineSeparator)
        let line2Parts = [stats.latencyMs.map(words.latency), bitrateText, lossText].compactMap(\.self)
        return TelemetryHudState(lines: [line1, line2Parts.joined(separator: lineSeparator)])
    }

    var lines = [resFps]
    if !codecLine.isEmpty {
        lines.append(codecLine)
    }
    if !latencyParts.isEmpty {
        lines.append(latencyParts.joined(separator: lineSeparator))
    }
    let line4 = [bitrateText, lossText, audioText].compactMap(\.self).joined(separator: lineSeparator)
    if !line4.isEmpty {
        lines.append(line4)
    }
    return TelemetryHudState(lines: lines)
}

private func telemetryCodecText(_ codec: String?) -> String? {
    guard let codec, !codec.isEmpty else { return nil }
    return codec
}

private func telemetryStrategyText(_ strategy: String?, words: L10n) -> String? {
    switch strategy?.lowercased() {
    case "virtual": words.captureVirtual
    case "mirror": words.captureMirror
    default: nil
    }
}

private func telemetryLatencyParts(_ stats: ScreenStreamStats, words: L10n) -> [String] {
    var parts: [String] = []
    if let e2e = stats.latencyMs {
        parts.append(words.latency(e2e))
    }
    if let rtt = stats.rttMs {
        parts.append(words.telemetryRtt(rtt))
    }
    if let dec = stats.decodeMs {
        parts.append(words.telemetryDecode(dec))
    }
    return parts
}

private func telemetryAudioText(_ state: TelemetryAudioState, words: L10n) -> String {
    switch state {
    case .soundOn: words.soundOn
    case .soundOff: words.soundOff
    case .soundElsewhere: words.soundElsewhere
    case .noSound: words.noSound
    }
}

private func telemetryDecimal(_ value: Double, locale: Locale) -> String {
    String(format: "%.1f", locale: locale, max(0, value))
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
