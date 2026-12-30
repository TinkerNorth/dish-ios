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

/// Active `.forceCloseApp` confirmation derived from the canonical `PlayOverlayStack`
/// so `PictureBannerView` never owns a local `@State` dialog invisible to `Escape`.
func activeForceCloseConfirm(for picture: PictureCoverState?) -> CloseAppConfirmState? {
    guard let picture,
          case .forceCloseApp = picture.overlay.playOverlayStack.activeConfirmation else { return nil }
    return picture.banner?.forceCloseConfirm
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

/// Active PC picture ground + D-96..D-108 overlay, 5-mode touch & HUD state on `PlayCover`.
struct PictureCoverState: Equatable {
    let pcId: String
    let pcName: String
    let maxFps: Int
    let streamFps: Int
    let pacingMode: StreamPacingMode
    let isRegularWidth: Bool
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
}

func pictureCoverState(
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    activeScreen: PlayScreen,
    controlMode: PlayControlMode? = nil,
    window: WindowFacts = .phone,
    words: L10n = .app
) -> PictureCoverState? {
    guard let pcId = picture.pcId else { return nil }
    let pcName = picture.pcName ?? pcId
    let overlayVisible = overlay.isOverlayVisible
    let isDesktop = picture.sessionInputMode == .desktop
    let resolvedMode = resolvePictureControlMode(picture: picture, activeScreen: activeScreen, override: controlMode)
    let isTouchLayer = activeScreen != .picture || resolvedMode != .none
    let touchStyle: DesktopTouchStyle = resolvedMode == .directTouch ? .directTouch : .trackpad
    let showsTouchSurface = resolvedMode.showsTouchpadOrMouse
    let videoDims = resolvedPictureVideoDims(picture)
    let condensed = isTelemetryCondensed(picture: picture, window: window)
    return PictureCoverState(
        pcId: pcId,
        pcName: pcName,
        maxFps: picture.displayMaxFps,
        streamFps: picture.quickSettings.frameRate.fps ?? picture.displayMaxFps,
        pacingMode: picture.quickSettings.pacingMode,
        isRegularWidth: window.width == .regular,
        controlMode: resolvedMode,
        overlayVisible: overlayVisible,
        telemetryHudEnabled: picture.telemetryHudEnabled,
        telemetryHudMode: picture.telemetryHudMode,
        telemetryAudioState: picture.audioState,
        telemetryCondensed: condensed,
        telemetryTopOffset: overlayVisible ? DishSize.telemetryHudOverlayOffset : 0,
        showsSummonHandle: (isTouchLayer || isDesktop) && !overlayVisible,
        summonHandleLabel: words.showOverlayControls,
        showsQuickPill: (isTouchLayer || isDesktop) && !overlayVisible,
        quickPillLabel: words.quickControlsMenuLabel,
        desktopOverlay: showsTouchSurface
            ? desktopOverlayState(touchStyle: touchStyle, videoWidth: videoDims.width, videoHeight: videoDims.height, words: words)
            : nil,
        showsGamepadOverlay: resolvedMode.showsGamepad,
        diagnosticBanner: pictureDiagnosticBannerState(overlay.diagnosticFix, words: words),
        banner: pictureBannerState(picture: picture, overlay: overlay, words: words),
        overlay: pictureOverlayState(
            picture: picture,
            overlay: overlay,
            pcId: pcId,
            pcName: pcName,
            activeScreen: activeScreen,
            controlMode: resolvedMode,
            words: words
        )
    )
}

func pictureBannerState(
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    words: L10n = .app
) -> PictureBannerState? {
    guard let status = overlay.status else { return nil }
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
        return stillRunningBanner(picture: picture, overlay: overlay, words: words)
    case .couldntPlaySound:
        return simpleBanner(words.couldntPlayTheSound, mark: .ring(DishTheme.muted), color: DishTheme.muted)
    case .soundOff:
        return simpleBanner(words.soundOff, mark: .ring(DishTheme.muted), color: DishTheme.muted)
    }
}

private func simpleBanner(_ text: String, mark: StatusMark, color: Color) -> PictureBannerState {
    PictureBannerState(text: text, mark: mark, textColor: color, forceCloseConfirm: nil, dismissTitle: nil)
}

private func stillRunningBanner(picture: ActivePictureFacts, overlay: PlayOverlayFacts, words: L10n) -> PictureBannerState {
    let appName = overlay.stillRunningAppName ?? picture.appName ?? words.appStillRunning
    let hasName = overlay.stillRunningAppName != nil || picture.appName != nil
    let text = hasName ? words.appIsStillRunning(appName) : words.appStillRunning
    let forceConfirm: CloseAppConfirmState? = if !picture.appIsDesktop,
                                                 let appId = overlay.stillRunningAppId ?? picture.appId,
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

private func resolvedPictureVideoDims(_ picture: ActivePictureFacts) -> (width: Int, height: Int) {
    if picture.stats.width > 0, picture.stats.height > 0 {
        return (picture.stats.width, picture.stats.height)
    }
    guard let video = picture.streamVideo, video.width > 0, video.height > 0 else { return (0, 0) }
    return (video.width, video.height)
}

/// The control mode a play screen opens in before the person picks one.
func defaultControlMode(for screen: PlayScreen, picture: ActivePictureFacts) -> PlayControlMode {
    switch screen {
    case .gamepad: .gamepad
    case .mouse, .touchpad: .trackpad
    case .picture:
        if picture.sessionInputMode == .desktop {
            picture.desktopTouchStyle == .directTouch ? .directTouch : .trackpad
        } else {
            .none
        }
    }
}

private func resolvePictureControlMode(
    picture: ActivePictureFacts,
    activeScreen: PlayScreen,
    override: PlayControlMode?
) -> PlayControlMode {
    if let override {
        return override
    }
    if activeScreen == .gamepad {
        return .gamepad
    }
    guard picture.sessionInputMode == .desktop else { return .none }
    return picture.desktopTouchStyle == .directTouch ? .directTouch : .trackpad
}

private func isTelemetryCondensed(picture: ActivePictureFacts, window: WindowFacts) -> Bool {
    picture.telemetryHudMode == .compact || (window.width == .compact && window.shape == .portrait)
}

/// Selects the active pill over a controller-only PlayCover (no live picture)
/// or maps picture status for compatibility tests.
func effectivePlayPill(
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    session: SessionFact?,
    destination: DestinationFact? = nil,
    lowPower: LowPowerFact = .idle,
    words: L10n = .app
) -> PlayPillState? {
    guard let pcId = picture.pcId else {
        return playPill(session, destination: destination, lowPower: lowPower, words: words)
    }
    let pcName = picture.pcName ?? pcId
    if let status = overlay.status {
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
