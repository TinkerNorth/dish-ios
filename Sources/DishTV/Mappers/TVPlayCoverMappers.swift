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
    /// The PC whose telemetry the overlay draws; nil while the overlay is off.
    package let telemetryHudPcId: String?
    package let overlayVisible: Bool
    package let activeSubmenu: PlayOverlaySubmenu?
    package let activeConfirm: PlayOverlayConfirmation?
    package let banner: TVPlayBannerItem?
    package let interactiveChrome: Bool
    package let showFocusSentinel: Bool
    package let showSwitchAppStrip: Bool
    package let isBlockingSubmenuOpen: Bool
    package let canSaveForGame: Bool
    package let streamFps: Int
    package let chromeKey: TVChromeOwnershipKey
    package let confirmTitle: String
    package let confirmMessage: String
}

package func tvPlayCoverChromeState(
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    words: L10n = .app
) -> TVPlayCoverChromeState {
    let stack = overlay.stack
    let banner = tvPlayStatusBanner(picture: picture, overlay: overlay, words: words)
    let bannerActionable = banner?.isActionable == true
    let activeSubmenu = stack.activeSubmenu
    let activeConfirm = stack.activeConfirmation
    let drawerOrDialogOpen = activeSubmenu != nil || activeConfirm != nil
    let interactiveChrome = drawerOrDialogOpen || bannerActionable
    return TVPlayCoverChromeState(
        pcId: picture.pcId ?? "",
        telemetryHudPcId: picture.telemetryHudEnabled ? picture.pcId : nil,
        overlayVisible: overlay.isOverlayVisible,
        activeSubmenu: activeSubmenu,
        activeConfirm: activeConfirm,
        banner: banner,
        interactiveChrome: interactiveChrome,
        showFocusSentinel: !overlay.isOverlayVisible && !interactiveChrome,
        showSwitchAppStrip: activeSubmenu == .switchApp,
        isBlockingSubmenuOpen: activeSubmenu != nil && activeSubmenu != .switchApp,
        canSaveForGame: !picture.appIsDesktop && picture.appId != nil,
        streamFps: picture.quickSettings.frameRate.fps ?? picture.displayMaxFps,
        chromeKey: TVChromeOwnershipKey(
            overlayVisible: overlay.isOverlayVisible,
            interactiveChrome: interactiveChrome,
            bannerActionable: bannerActionable
        ),
        confirmTitle: tvConfirmDialogTitle(activeConfirm, picture: picture, overlay: overlay, words: words),
        confirmMessage: tvConfirmDialogMessage(activeConfirm, overlay: overlay, words: words)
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

package func tvPlayStatusBanner(
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    words: L10n = .app
) -> TVPlayBannerItem? {
    if let status = overlay.status {
        return bannerForStatus(status, picture: picture, overlay: overlay, words: words)
    }
    if let fix = overlay.diagnosticFix {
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

/// What "Close app" asks to confirm: the app by the name the picture has
/// for it, and by its id when it has none.
package func tvCloseAppConfirmation(appId: String, picture: ActivePictureFacts) -> PlayOverlayConfirmation {
    .closeApp(appId: appId, appName: picture.appName ?? appId)
}

/// What "Force close" asks to confirm: the app that is still running by its
/// own name first, then as the picture names it, then by its id.
package func tvForceCloseAppConfirmation(
    appId: String,
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts
) -> PlayOverlayConfirmation {
    .forceCloseApp(appId: appId, appName: overlay.stillRunningAppName ?? picture.appName ?? appId)
}

package func tvForceCloseAppId(picture: ActivePictureFacts, overlay: PlayOverlayFacts) -> String? {
    guard !picture.appIsDesktop,
          let appId = overlay.stillRunningAppId ?? picture.appId,
          appId != ScreenDecisions.desktopAppId else { return nil }
    return appId
}

package func tvForceCloseAppName(picture: ActivePictureFacts, overlay: PlayOverlayFacts, words: L10n = .app) -> String {
    overlay.stillRunningAppName ?? picture.appName ?? words.appStillRunning
}

private func bannerForStatus(
    _ status: PicturePillStatus,
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    words: L10n
) -> TVPlayBannerItem {
    switch status {
    case .starting: return simpleBanner(words.screenStarting, color: DishTheme.onSurface)
    case .applying: return simpleBanner(words.applyingStatus, color: DishTheme.onSurface)
    case .switching: return simpleBanner(words.switchingStatus, color: DishTheme.onSurface)
    case .stoppedResponding: return simpleBanner(words.stoppedResponding, color: DishTheme.warning)
    case .screenNotAvailable: return simpleBanner(words.screenNotAvailable, color: DishTheme.warning)
    case .closing: return simpleBanner(words.appClosing, color: DishTheme.onSurface)
    case .stillRunning:
        let name = tvForceCloseAppName(picture: picture, overlay: overlay, words: words)
        return TVPlayBannerItem(
            text: words.appIsStillRunning(name),
            textColor: DishTheme.warning,
            showForceClose: tvForceCloseAppId(picture: picture, overlay: overlay) != nil,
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
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    words: L10n = .app
) -> String {
    switch confirm {
    case let .closeApp(_, name): words.closeAppConfirmTitle(name)
    case let .forceCloseApp(_, name): words.forceCloseConfirmTitle(name)
    case .discardPendingChanges: words.discardPendingChangesTitle
    case nil: words.forceCloseConfirmTitle(tvForceCloseAppName(picture: picture, overlay: overlay, words: words))
    }
}

/// Pure body derivation for `TVPlayCover` confirmation dialogs backed by `PlayOverlayStack`.
package func tvConfirmDialogMessage(
    _ confirm: PlayOverlayConfirmation?,
    overlay: PlayOverlayFacts,
    words: L10n = .app
) -> String {
    switch confirm {
    case let .closeApp(_, name):
        let viewers = overlay.multiStreamFacts.activeViewerCount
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
    picture: ActivePictureFacts,
    overlay: PlayOverlayFacts,
    showSwitchAppStrip: Bool,
    words: L10n = .app
) -> TVCommandOverlayState {
    let pc = picture.pcName ?? picture.pcId ?? words.pc
    let title = picture.appName.flatMap { $0.isEmpty ? nil : [$0, pc].joined(separator: lineSeparator) } ?? pc
    let closeableId: String? = (!picture.appIsDesktop
        && picture.appId != nil
        && picture.appId != ScreenDecisions.desktopAppId) ? picture.appId : nil
    let isDesktop = picture.sessionInputMode == .desktop
    let switchRows = overlay.apps.map { app in
        TVCommandOverlayState.SwitchAppRow(
            id: app.id,
            title: app.name.isEmpty ? app.id : app.name,
            isCurrent: app.id == picture.appId
        )
    }
    return TVCommandOverlayState(
        overlayTitle: title,
        showSoundBadge: overlay.soundSupported && !overlay.soundHere,
        soundBadgeTitle: picture.audioState == .soundElsewhere ? words.soundElsewhere : words.soundMutedBadge,
        closeableAppId: closeableId,
        isForceCloseEscalated: closeableId != nil && overlay.stillRunningAppId == closeableId,
        isDesktopMode: isDesktop,
        inputModeTitle: isDesktop ? words.desktopMode : words.gameMode,
        showsSwitchAppControl: !switchRows.isEmpty,
        showSwitchAppRows: showSwitchAppStrip && !switchRows.isEmpty,
        switchApps: switchRows,
        showMoveScreen: picture.isSatellite,
        viewersLabel: tvCommandViewersLabel(overlay.multiStreamFacts, words: words),
        soundHere: overlay.soundHere,
        soundSupported: overlay.soundSupported,
        telemetryEnabled: picture.telemetryHudEnabled,
        telemetryTitle: tvCommandTelemetryTitle(picture.telemetryHudMode, words: words)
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

package func tvDestinationDrawerState(destination: PlayDestinationFacts, words: L10n = .app) -> TVDestinationDrawerState {
    let rows = destination.targets.targets.map { target in
        let isSelected: Bool = if case let .cast(id, _, _) = destination.placement {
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
        ? (destination.targets.searching ? words.lookingForTVs : words.noTVsFound)
        : nil
    return TVDestinationDrawerState(
        selfSelected: destination.placement == .selfDevice,
        showCastFirewallHint: destination.targets.castBlocked,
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
