// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Equatable focus/chrome ownership key observed by `TVPlayCover` so
/// transitions where `chromeOpen` stays `true -> true` (such as command overlay
/// dismissing while an actionable status banner remains visible) still move
/// tvOS focus deterministically to `.banner`.
package struct TVChromeOwnershipKey: Equatable, Sendable {
    package let overlayVisible: Bool
    package let interactiveChrome: Bool
    package let bannerActionable: Bool

    package init(overlayVisible: Bool, interactiveChrome: Bool, bannerActionable: Bool) {
        self.overlayVisible = overlayVisible
        self.interactiveChrome = interactiveChrome
        self.bannerActionable = bannerActionable
    }

    package var chromeOpen: Bool {
        overlayVisible || interactiveChrome
    }

    package var shouldFocusBanner: Bool {
        bannerActionable && !overlayVisible
    }
}

/// Derived PlayCover chrome state so `TVPlayCover` contains zero boolean rules or fallbacks.
package struct TVPlayCoverChromeState {
    package let pcId: String
    package let overlayVisible: Bool
    package let activeSubmenu: PlayOverlaySubmenu?
    package let activeConfirm: PlayOverlayConfirmation?
    package let banner: TVPlayBannerItem?
    package let interactiveChrome: Bool
    package let showFocusSentinel: Bool
    package let showSwitchAppStrip: Bool
    package let isBlockingSubmenuOpen: Bool
    package let showNonSwitchSubmenu: Bool
    package let canSaveForGame: Bool
    package let streamFps: Int
    package let chromeKey: TVChromeOwnershipKey
    package let confirmTitle: String
    package let confirmMessage: String
}

package func tvPlayCoverChromeState(
    screenPlay: ScreenPlayFacts,
    words: L10n = .app
) -> TVPlayCoverChromeState {
    let stack = screenPlay.picturePlayOverlayStack
    let banner = tvPlayStatusBanner(screenPlay: screenPlay, words: words)
    let bannerActionable = banner?.isActionable == true
    let activeSubmenu = stack.activeSubmenu
    let activeConfirm = stack.activeConfirmation
    let drawerOrDialogOpen = activeSubmenu != nil || activeConfirm != nil
    let interactiveChrome = drawerOrDialogOpen || bannerActionable
    return TVPlayCoverChromeState(
        pcId: screenPlay.activePicturePcId ?? "",
        overlayVisible: screenPlay.pictureOverlayVisible,
        activeSubmenu: activeSubmenu,
        activeConfirm: activeConfirm,
        banner: banner,
        interactiveChrome: interactiveChrome,
        showFocusSentinel: !screenPlay.pictureOverlayVisible && !interactiveChrome,
        showSwitchAppStrip: activeSubmenu == .switchApp,
        isBlockingSubmenuOpen: activeSubmenu != nil && activeSubmenu != .switchApp,
        showNonSwitchSubmenu: activeSubmenu != nil && activeSubmenu != .switchApp,
        canSaveForGame: !screenPlay.pictureAppIsDesktop && screenPlay.pictureAppId != nil,
        streamFps: screenPlay.pictureQuickSettings.frameRate.fps ?? screenPlay.displayMaxFps,
        chromeKey: TVChromeOwnershipKey(
            overlayVisible: screenPlay.pictureOverlayVisible,
            interactiveChrome: interactiveChrome,
            bannerActionable: bannerActionable
        ),
        confirmTitle: tvConfirmDialogTitle(activeConfirm, screenPlay: screenPlay, words: words),
        confirmMessage: tvConfirmDialogMessage(activeConfirm, screenPlay: screenPlay, words: words)
    )
}

/// Priority transient non-blocking status & diagnostic banner over live video on Apple TV (`D-96`, `D-102`).
package struct TVPlayBannerItem {
    package let text: String
    package let textColor: Color
    package let showForceClose: Bool
    package let diagnosticFix: StreamDiagnosticFix?
    package let dismissible: Bool

    package var isActionable: Bool {
        showForceClose || diagnosticFix != nil || dismissible
    }
}

package func tvPlayStatusBanner(screenPlay: ScreenPlayFacts, words: L10n = .app) -> TVPlayBannerItem? {
    if let status = screenPlay.pictureStatus {
        return bannerForStatus(status, screenPlay: screenPlay, words: words)
    }
    if let fix = screenPlay.pictureDiagnosticFix {
        let copy = tvDiagnosticFixCopy(fix, words: words)
        return TVPlayBannerItem(
            text: copy.message,
            textColor: DishTheme.warning,
            showForceClose: false,
            diagnosticFix: fix,
            dismissible: false
        )
    }
    return nil
}

package func tvForceCloseAppId(_ screenPlay: ScreenPlayFacts) -> String? {
    guard !screenPlay.pictureAppIsDesktop,
          let appId = screenPlay.pictureStillRunningAppId ?? screenPlay.pictureAppId,
          appId != ScreenDecisions.desktopAppId else { return nil }
    return appId
}

package func tvForceCloseAppName(_ screenPlay: ScreenPlayFacts, words: L10n = .app) -> String {
    screenPlay.pictureStillRunningAppName ?? screenPlay.pictureAppName ?? words.appStillRunning
}

private func bannerForStatus(_ status: PicturePillStatus, screenPlay: ScreenPlayFacts, words: L10n) -> TVPlayBannerItem {
    switch status {
    case .starting: return simpleBanner(words.screenStarting, color: DishTheme.onSurface)
    case .applying: return simpleBanner(words.applyingStatus, color: DishTheme.onSurface)
    case .switching: return simpleBanner(words.switchingStatus, color: DishTheme.onSurface)
    case .stoppedResponding: return simpleBanner(words.stoppedResponding, color: DishTheme.warning)
    case .screenNotAvailable: return simpleBanner(words.screenNotAvailable, color: DishTheme.warning)
    case .closing: return simpleBanner(words.appClosing, color: DishTheme.onSurface)
    case .stillRunning:
        let name = tvForceCloseAppName(screenPlay, words: words)
        return TVPlayBannerItem(
            text: words.appIsStillRunning(name),
            textColor: DishTheme.warning,
            showForceClose: tvForceCloseAppId(screenPlay) != nil,
            diagnosticFix: nil,
            dismissible: true
        )
    case .couldntPlaySound: return simpleBanner(words.couldntPlayTheSound, color: DishTheme.muted)
    case .soundOff: return simpleBanner(words.soundOff, color: DishTheme.muted)
    }
}

private func simpleBanner(_ text: String, color: Color) -> TVPlayBannerItem {
    TVPlayBannerItem(text: text, textColor: color, showForceClose: false, diagnosticFix: nil, dismissible: false)
}

/// Pure title derivation for `TVPlayCover` confirmation dialogs backed by `PlayOverlayStack`.
package func tvConfirmDialogTitle(
    _ confirm: PlayOverlayConfirmation?,
    screenPlay: ScreenPlayFacts,
    words: L10n = .app
) -> String {
    switch confirm {
    case let .closeApp(_, name): words.closeAppConfirmTitle(name)
    case let .forceCloseApp(_, name): words.forceCloseConfirmTitle(name)
    case .discardPendingChanges: words.discardPendingChangesTitle
    case nil: words.forceCloseConfirmTitle(tvForceCloseAppName(screenPlay, words: words))
    }
}

/// Pure body derivation for `TVPlayCover` confirmation dialogs backed by `PlayOverlayStack`.
package func tvConfirmDialogMessage(
    _ confirm: PlayOverlayConfirmation?,
    screenPlay: ScreenPlayFacts,
    words: L10n = .app
) -> String {
    switch confirm {
    case let .closeApp(_, name):
        let viewers = screenPlay.pictureMultiStreamFacts.activeViewerCount
        if viewers > 1 {
            return words.closesAppForAllViewers(name, viewers)
        }
        return paragraph(words.closeAppConfirmBody, words.closeAppStopsEverywhereNote)
    case let .forceCloseApp(_, name):
        return words.unsavedProgressWillBeLost(name)
    case .discardPendingChanges:
        return words.discardPendingChangesMessage
    case nil:
        return ""
    }
}

/// Pure derived view state for `TVCommandOverlay`.
package struct TVCommandOverlayState {
    package struct SwitchAppRow: Identifiable {
        package let id: String
        package let title: String
        package let isCurrent: Bool
    }

    package let overlayTitle: String
    package let showSoundBadge: Bool
    package let soundBadgeTitle: String
    package let closeableAppId: String?
    package let isForceCloseEscalated: Bool
    package let isDesktopMode: Bool
    package let inputModeTitle: String
    package let showsSwitchAppControl: Bool
    package let showSwitchAppRows: Bool
    package let switchApps: [SwitchAppRow]
    package let showMoveScreen: Bool
    package let viewersLabel: String?
    package let soundHere: Bool
    package let soundSupported: Bool
    package let telemetryEnabled: Bool
    package let telemetryTitle: String
}

package func tvCommandOverlayState(
    screenPlay: ScreenPlayFacts,
    showSwitchAppStrip: Bool,
    words: L10n = .app
) -> TVCommandOverlayState {
    let pc = screenPlay.activePicturePcName ?? screenPlay.activePicturePcId ?? words.pc
    let title = screenPlay.pictureAppName.flatMap { $0.isEmpty ? nil : [$0, pc].joined(separator: lineSeparator) } ?? pc
    let closeableId: String? = (!screenPlay.pictureAppIsDesktop
        && screenPlay.pictureAppId != nil
        && screenPlay.pictureAppId != ScreenDecisions.desktopAppId) ? screenPlay.pictureAppId : nil
    let isDesktop = screenPlay.pictureSessionInputMode == .desktop
    let switchRows = screenPlay.pictureApps.map { app in
        TVCommandOverlayState.SwitchAppRow(
            id: app.id,
            title: app.name.isEmpty ? app.id : app.name,
            isCurrent: app.id == screenPlay.pictureAppId
        )
    }
    return TVCommandOverlayState(
        overlayTitle: title,
        showSoundBadge: screenPlay.pictureSoundSupported && !screenPlay.pictureSoundHere,
        soundBadgeTitle: screenPlay.pictureAudioState == .soundElsewhere ? words.soundElsewhere : words.soundMutedBadge,
        closeableAppId: closeableId,
        isForceCloseEscalated: closeableId != nil && screenPlay.pictureStillRunningAppId == closeableId,
        isDesktopMode: isDesktop,
        inputModeTitle: isDesktop ? words.desktopMode : words.gameMode,
        showsSwitchAppControl: !switchRows.isEmpty,
        showSwitchAppRows: showSwitchAppStrip && !switchRows.isEmpty,
        switchApps: switchRows,
        showMoveScreen: screenPlay.pictureIsSatellite,
        viewersLabel: tvCommandViewersLabel(screenPlay.pictureMultiStreamFacts, words: words),
        soundHere: screenPlay.pictureSoundHere,
        soundSupported: screenPlay.pictureSoundSupported,
        telemetryEnabled: screenPlay.pictureTelemetryHudEnabled,
        telemetryTitle: tvCommandTelemetryTitle(screenPlay.pictureTelemetryHudMode, words: words)
    )
}

private func tvCommandViewersLabel(_ multiStream: MultiStreamFacts, words: L10n) -> String? {
    guard multiStream.enabled else { return nil }
    let count = max(1, multiStream.activeViewerCount)
    return count == 1 ? words.singleViewerCount : words.viewersCount(count)
}

private func tvCommandTelemetryTitle(_ mode: TelemetryHudMode, words: L10n) -> String {
    switch mode {
    case .off: words.telemetry
    case .compact: [words.telemetry, words.telemetryCompact].joined(separator: lineSeparator)
    case .full: [words.telemetry, words.telemetryFull].joined(separator: lineSeparator)
    }
}

/// Pure view state for `TVPlayDestinationDrawer`.
package struct TVDestinationDrawerState {
    package struct TargetRow: Identifiable {
        package let id: String
        package let title: String
        package let selected: Bool
    }

    package let selfSelected: Bool
    package let showCastFirewallHint: Bool
    package let targets: [TargetRow]
    package let emptyText: String?
}

package func tvDestinationDrawerState(fact: PcScreenFact?, words: L10n = .app) -> TVDestinationDrawerState {
    let placement = fact?.state?.video.placement ?? .none
    let rawTargets = fact?.targets.targets ?? []
    let rows = rawTargets.map { target in
        let isSelected: Bool = if case let .cast(id, _, _) = placement {
            id == target.id
        } else {
            false
        }
        return TVDestinationDrawerState.TargetRow(
            id: target.id,
            title: target.nativeDish?.name ?? target.name,
            selected: isSelected
        )
    }
    let emptyText: String? = rows.isEmpty
        ? (fact?.targets.searching == true ? words.lookingForTVs : words.noTVsFound)
        : nil
    return TVDestinationDrawerState(
        selfSelected: placement == .selfDevice,
        showCastFirewallHint: fact?.targets.castBlocked == true,
        targets: rows,
        emptyText: emptyText
    )
}

/// Pure view state for `TVStreamRosterDrawer`.
package struct TVRosterDrawerState {
    package struct DisplayRow: Identifiable {
        package let id: String
        package let title: String
        package let selected: Bool
    }

    package struct EntryRow: Identifiable {
        package let id: String
        package let title: String
        package let policyText: String
        package let showAdminControls: Bool
        package let policy: StreamInputPolicyDto
    }

    package let displays: [DisplayRow]
    package let entries: [EntryRow]
    package let isAdmin: Bool
    package let panicMuted: Bool
    package let panicButtonTitle: String
}

package func tvRosterDrawerState(facts: MultiStreamFacts, words: L10n = .app) -> TVRosterDrawerState {
    let myDisplayId = facts.roster.first(where: \.isSelf)?.displayId
    let displays = facts.displays.map { display in
        TVRosterDrawerState.DisplayRow(
            id: display.id,
            title: display.name.isEmpty ? words.virtualDisplay : display.name,
            selected: display.id == myDisplayId
        )
    }
    let entries = facts.roster.map { entry in
        TVRosterDrawerState.EntryRow(
            id: entry.streamId,
            title: entry.deviceName.isEmpty ? entry.deviceId : entry.deviceName,
            policyText: tvStreamPolicyLabel(entry.inputPolicy, pending: entry.pendingApproval, words: words),
            showAdminControls: facts.isAdmin && !entry.isSelf,
            policy: entry.inputPolicy
        )
    }
    return TVRosterDrawerState(
        displays: displays,
        entries: entries,
        isAdmin: facts.isAdmin,
        panicMuted: facts.panicMuted,
        panicButtonTitle: facts.panicMuted ? words.unmuteGuestsAction : words.panicMuteGuestsAction
    )
}

package func tvStreamPolicyLabel(_ policy: StreamInputPolicyDto, pending: Bool, words: L10n = .app) -> String {
    if pending {
        return words.inputPolicyPendingApproval
    }
    switch policy {
    case .interactive: return words.inputPolicyInteractive
    case .gamepadOnly: return words.inputPolicyGamepadOnly
    case .viewOnly: return words.inputPolicyViewOnly
    }
}
