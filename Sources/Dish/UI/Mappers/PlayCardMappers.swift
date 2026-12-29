// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// What a Play card's tiles, buttons, and context menu can trigger (D-91).
enum PlayCardAction: Hashable, Sendable {
    case openPcDetail(id: String)
    case openGameLibrary(pcId: String)
    case openGameDetail(pcId: String, appId: String)
    case closeApp(pcId: String, appId: String)
    case pressTile(pcId: String, appId: String, cardStaysInView: Bool)
    case showHere(pcId: String)
    case soundHere(pcId: String, enabled: Bool)
    case soundWithScreen(pcId: String)
    case stop(pcId: String)
    case reconnect(pcId: String)
    case pairAgain(pcId: String)
    case openDestination(pcId: String)
    case openCastRemote(pcId: String)
    case updateDish
}

/// Glyph drawn on an app tile or PC detail app row.
enum AppTileIcon: Equatable {
    case symbol(String)
    case bigPicture
}

/// One tile in a Play card's app row (up to 3 tiles; 2 + `All apps` when > 3).
struct AppTileState: Equatable, Identifiable {
    let id: String
    let name: String
    let icon: AppTileIcon
    let artworkRequest: AppArtworkRequest?
    let isAllApps: Bool
    let isKnownName: Bool
    let running: Bool
    let selected: Bool
    let enabled: Bool
    let accessibilityLabel: String
    let accessibilityValue: String?
    let accessibilityHint: String?
    let action: PlayCardAction
    let menu: RowActionsState<PlayCardAction>
}

/// The Play card's single now-before-then status line (plus optional muted `Sound off`).
struct PlayCardStatusState: Equatable {
    let mark: StatusMark
    let text: String
    let textColor: Color
    let soundOffSuffix: String?
}

/// The Play card's `Sound here` toggle button.
struct PlayCardSoundButtonState: Equatable {
    let title: String
    let symbol: String
    let isOn: Bool
    let disabled: Bool
    let accessibilityValue: String
    let accessibilityHint: String
    let action: PlayCardAction
}

/// A non-toggle button in a Play card's action bar (`Stop`, or a PC connection fix).
struct PlayCardBarButtonState: Equatable, Identifiable {
    let id: String
    let title: String
    let symbol: String
    let emphasis: CardActionEmphasis
    let disabled: Bool
    let accessibilityHint: String
    let action: PlayCardAction
}

/// Complete pure UI state for one D-91 Play card on Home (`A1–A33`).
struct PlayCardState: Equatable, Identifiable {
    let id: String
    let symbol: String
    let name: String
    let detail: String
    let status: PlayCardStatusState
    let destinationPill: PlayCardDestinationPillState?
    let castBanner: PlayCardCastBannerState?
    let tiles: [AppTileState]
    let soundButton: PlayCardSoundButtonState?
    let secondaryButton: PlayCardBarButtonState?
    let page: Page
    let headerAccessibilityLabel: String
    let menu: RowActionsState<PlayCardAction>

    init(
        id: String,
        symbol: String,
        name: String,
        detail: String,
        status: PlayCardStatusState,
        destinationPill: PlayCardDestinationPillState? = nil,
        castBanner: PlayCardCastBannerState? = nil,
        tiles: [AppTileState],
        soundButton: PlayCardSoundButtonState?,
        secondaryButton: PlayCardBarButtonState?,
        page: Page,
        headerAccessibilityLabel: String,
        menu: RowActionsState<PlayCardAction>
    ) {
        self.id = id
        self.symbol = symbol
        self.name = name
        self.detail = detail
        self.status = status
        self.destinationPill = destinationPill
        self.castBanner = castBanner
        self.tiles = tiles
        self.soundButton = soundButton
        self.secondaryButton = secondaryButton
        self.page = page
        self.headerAccessibilityLabel = headerAccessibilityLabel
        self.menu = menu
    }
}

// MARK: - Mapping

func playCardState(
    _ pc: PcScreenFact,
    connection: ConnectionFact?,
    words: L10n = .app
) -> PlayCardState {
    let pcName = pc.pcName.isEmpty ? (connection.map(connectionTitle) ?? pc.id) : pc.pcName
    let detail = playCardDetail(connection, words: words)
    let resolved = resolvePlayCardStatus(pc, connection: connection, words: words)
    let tiles = buildAppTiles(pc, pcName: pcName, enabled: resolved.tilesEnabled, statusText: resolved.status.text, words: words)
    let bar = buildActionBar(pc, pcName: pcName, resolved: resolved, words: words)
    let menu = buildPlayCardMenu(pc, resolved: resolved, words: words)
    let spokenHeader = [words.playSection, pcName, detail, resolved.status.text].filter { !$0.isEmpty }.joined(separator: ", ")
    return PlayCardState(
        id: pc.id,
        symbol: satelliteSymbol,
        name: pcName,
        detail: detail,
        status: resolved.status,
        destinationPill: buildPlayCardDestinationPill(pc, words: words),
        castBanner: buildPlayCardCastBanner(pc, words: words),
        tiles: tiles,
        soundButton: bar.sound,
        secondaryButton: bar.secondary,
        page: .pcDetail(id: pc.id),
        headerAccessibilityLabel: spokenHeader,
        menu: menu
    )
}

func appIcon(for kind: String) -> AppTileIcon {
    switch kind {
    case "desktop": .symbol(DishSymbol.pc)
    case "steamBigPicture": .bigPicture
    case "playnite": .symbol(DishSymbol.appPlaynite)
    default: .symbol(DishSymbol.appGeneric)
    }
}

func appDisplayName(kind: String, rawName: String, words: L10n = .app) -> (name: String, known: Bool) {
    switch kind {
    case "desktop": (words.desktopApp, true)
    case "steamBigPicture": ("Steam Big Picture", true)
    case "playnite": ("Playnite", true)
    default: (rawName, false)
    }
}

/// Maps `ScreenEndReason` for a sound-alone ending into D-91 tier-4 toast words.
func soundEndedMessage(for reason: ScreenEndReason, words: L10n = .app) -> String {
    switch ScreenDecisions.soundEnding(for: reason) {
    case .anotherDeviceTookSound: words.anotherDeviceTookTheSound
    case .couldntPlaySound: words.couldntPlayTheSound
    case .soundConnectionLost: words.soundConnectionLost
    case .soundStopped: words.soundStopped
    }
}

/// Maps auto-bound controller count / name into D-91 tier-4 toast words.
func autoBoundToastMessage(names: [String], pcName: String, words: L10n = .app) -> String {
    if names.count == 1, let single = names.first {
        return words.controllerBoundToPC(single, pcName)
    }
    return words.controllersBoundToPC(names.count, pcName)
}

// MARK: - App Row

private struct AppEntry {
    let id: String
    let kind: String
    let rawName: String
    let running: Bool
    let closing: Bool
    let hasArt: Bool
    let artEtag: String?
}

private func effectiveApps(for pc: PcScreenFact, words: L10n) -> [AppEntry] {
    if pc.linkState == .connected || pc.linkState == .unstable, let liveApps = pc.state?.apps {
        let visible = liveApps.filter { !$0.hidden }
        if !visible.isEmpty {
            return visible.map { app in
                AppEntry(
                    id: app.id,
                    kind: app.kind,
                    rawName: app.name,
                    running: app.running && app.kind != "desktop",
                    closing: app.closing || pc.closingAppIds.contains(app.id),
                    hasArt: app.hasArtwork(for: .cover),
                    artEtag: app.artworkEtag(for: .cover)
                )
            }
        }
    }
    if !pc.rememberedApps.isEmpty {
        return pc.rememberedApps.map {
            AppEntry(
                id: $0.id,
                kind: $0.kind,
                rawName: $0.name,
                running: false,
                closing: false,
                hasArt: $0.hasArt,
                artEtag: $0.artEtag
            )
        }
    }
    return [AppEntry(
        id: ScreenDecisions.desktopAppId,
        kind: "desktop",
        rawName: words.desktopApp,
        running: false,
        closing: false,
        hasArt: false,
        artEtag: nil
    )]
}

private struct TileContext {
    let pcId: String
    let pcName: String
    let placement: ScreenVideoPlacement
    let currentAppId: String?
    let enabled: Bool
    let staysInView: Bool
    let statusText: String
    let words: L10n
}

private func buildAppTiles(
    _ pc: PcScreenFact,
    pcName: String,
    enabled: Bool,
    statusText: String,
    words: L10n
) -> [AppTileState] {
    let all = effectiveApps(for: pc, words: words)
    let placement = (pc.linkState == .connected || pc.linkState == .unstable) ? (pc.state?.video.placement ?? .none) : .none
    let currentAppId = placement != .none ? pc.state?.app?.id : nil
    let staysInView = switch placement {
    case .otherDevice, .cast: true
    case .none, .selfDevice: false
    }
    let context = TileContext(
        pcId: pc.id,
        pcName: pcName,
        placement: placement,
        currentAppId: currentAppId,
        enabled: enabled,
        staysInView: staysInView,
        statusText: statusText,
        words: words
    )
    let visible: [AppEntry] = all.count > 3 ? Array(all.prefix(2)) : all
    var tiles = visible.map { makeAppTile($0, context: context) }
    if all.count > 3 {
        tiles.append(makeAllAppsTile(hidden: Array(all.dropFirst(2)), pcId: pc.id, currentAppId: currentAppId, words: words))
    }
    return tiles
}

private func makeAppTile(_ app: AppEntry, context: TileContext) -> AppTileState {
    let display = appDisplayName(kind: app.kind, rawName: app.rawName, words: context.words)
    let value = app.closing ? context.words.appClosing : (app.running ? context.words.appRunning : nil)
    let artwork: AppArtworkRequest? = if app.kind != "desktop", app.hasArt {
        AppArtworkRequest(pcId: context.pcId, appId: app.id, kind: .cover, etag: app.artEtag, maxPixelSize: 320)
    } else {
        nil
    }
    let playAction = PlayCardAction.pressTile(pcId: context.pcId, appId: app.id, cardStaysInView: context.staysInView)
    return AppTileState(
        id: app.id,
        name: display.name,
        icon: appIcon(for: app.kind),
        artworkRequest: artwork,
        isAllApps: false,
        isKnownName: display.known,
        running: app.running || app.closing,
        selected: context.currentAppId == app.id,
        enabled: context.enabled,
        accessibilityLabel: appTileAccessibilityLabel(
            appName: display.name,
            pcName: context.pcName,
            placement: context.placement,
            words: context.words
        ),
        accessibilityValue: value,
        accessibilityHint: context.enabled ? nil : context.statusText,
        action: playAction,
        menu: buildAppTileMenu(app: app, playAction: playAction, context: context)
    )
}

private func buildAppTileMenu(
    app: AppEntry,
    playAction: PlayCardAction,
    context: TileContext
) -> RowActionsState<PlayCardAction> {
    var menuActions = [
        RowActionItem(
            action: playAction,
            title: context.words.playSection,
            symbol: DishSymbol.resume,
            destructive: false
        ),
        RowActionItem(
            action: PlayCardAction.openGameDetail(pcId: context.pcId, appId: app.id),
            title: context.words.gameSettingsTitle,
            symbol: DishSymbol.quality,
            destructive: false
        )
    ]
    if app.running, app.kind != "desktop" {
        menuActions.append(RowActionItem(
            action: PlayCardAction.closeApp(pcId: context.pcId, appId: app.id),
            title: context.words.closeAppAction,
            symbol: DishSymbol.closeApp,
            destructive: true
        ))
    }
    return RowActionsState(actions: menuActions)
}

private func makeAllAppsTile(hidden: [AppEntry], pcId: String, currentAppId: String?, words: L10n) -> AppTileState {
    let hiddenRunning = hidden.contains { $0.running || $0.closing }
    let hiddenSelected = hidden.contains { currentAppId == $0.id }
    return AppTileState(
        id: "all-apps",
        name: words.allApps,
        icon: .symbol(DishSymbol.allApps),
        artworkRequest: nil,
        isAllApps: true,
        isKnownName: true,
        running: hiddenRunning,
        selected: hiddenSelected,
        enabled: true,
        accessibilityLabel: words.allApps,
        accessibilityValue: hiddenRunning ? words.appRunning : nil,
        accessibilityHint: nil,
        action: .openGameLibrary(pcId: pcId),
        menu: RowActionsState()
    )
}

private func appTileAccessibilityLabel(appName: String, pcName: String, placement: ScreenVideoPlacement, words: L10n) -> String {
    switch placement {
    case let .cast(_, targetName, _): words.playAppOnPCShownOn(appName, pcName, targetName)
    case .otherDevice: words.playAppOnPCShownOnAnotherDevice(appName, pcName)
    case .none, .selfDevice: words.playAppOnPC(appName, pcName)
    }
}

// MARK: - Action Bar & Context Menu

private struct PlayCardBar {
    let sound: PlayCardSoundButtonState?
    let secondary: PlayCardBarButtonState?
}

private func buildActionBar(_ pc: PcScreenFact, pcName: String, resolved: ResolvedPlayStatus, words: L10n) -> PlayCardBar {
    if let fix = resolved.fixButton {
        return PlayCardBar(sound: nil, secondary: fix)
    }
    guard resolved.showStreamActions else { return PlayCardBar(sound: nil, secondary: nil) }
    let placement = pc.state?.video.placement ?? .none
    let audioHere = pc.state?.audio.location == .selfDevice
    let pictureElsewhere = switch placement {
    case .otherDevice, .cast: true
    case .none, .selfDevice: false
    }
    let sound = (pictureElsewhere || audioHere)
        ? buildSoundButton(pc, pcName: pcName, audioHere: audioHere, resolved: resolved, words: words)
        : nil
    let stop: PlayCardBarButtonState? = placement != .none
        ? PlayCardBarButtonState(
            id: "stop",
            title: words.stopAction,
            symbol: DishSymbol.stop,
            emphasis: .tonal,
            disabled: resolved.streamActionsDisabled,
            accessibilityHint: pcName,
            action: .stop(pcId: pc.id)
        )
        : nil
    return PlayCardBar(sound: sound, secondary: stop)
}

private func buildSoundButton(
    _ pc: PcScreenFact,
    pcName: String,
    audioHere: Bool,
    resolved: ResolvedPlayStatus,
    words: L10n
) -> PlayCardSoundButtonState {
    let symbol = audioHere ? DishSymbol.soundActive : (resolved.soundOffEverywhere ? DishSymbol.soundOff : DishSymbol.soundIdle)
    let spokenValue: String = if !pc.soundSupported {
        words.soundNotSupported
    } else if resolved.soundOffEverywhere {
        words.soundOff
    } else {
        audioHere ? words.capabilityActive : words.capabilityOff
    }
    let hint = pc.soundSupported ? pcName : words.disabledReasonHint(pcName, words.soundNotSupported)
    return PlayCardSoundButtonState(
        title: words.soundHere,
        symbol: symbol,
        isOn: audioHere,
        disabled: resolved.streamActionsDisabled || !pc.soundSupported,
        accessibilityValue: spokenValue,
        accessibilityHint: hint,
        action: .soundHere(pcId: pc.id, enabled: !audioHere)
    )
}

private func buildPlayCardMenu(_ pc: PcScreenFact, resolved: ResolvedPlayStatus, words: L10n) -> RowActionsState<PlayCardAction> {
    let open = [RowActionItem(
        action: PlayCardAction.openPcDetail(id: pc.id),
        title: words.open,
        symbol: RowActionSymbol.openDetail,
        destructive: false
    )]
    if let fix = resolved.fixMenuItem {
        return RowActionsState(open: open, actions: [fix])
    }
    guard pc.linkState == .connected, pc.accessDecision == .allowed else { return RowActionsState(open: open) }
    return RowActionsState(open: open, actions: livePlayCardMenuActions(pc, soundOffEverywhere: resolved.soundOffEverywhere, words: words))
}

private func livePlayCardMenuActions(
    _ pc: PcScreenFact,
    soundOffEverywhere: Bool,
    words: L10n
) -> [RowActionItem<PlayCardAction>] {
    let placement = pc.state?.video.placement ?? .none
    let audioHere = pc.state?.audio.location == .selfDevice
    var actions: [RowActionItem<PlayCardAction>] = []
    if placement != .selfDevice {
        actions.append(RowActionItem(action: .showHere(pcId: pc.id), title: words.showHere, symbol: DishSymbol.picture, destructive: false))
    }
    if pc.soundSupported, !audioHere, placement != .selfDevice {
        actions.append(RowActionItem(
            action: .soundHere(pcId: pc.id, enabled: true),
            title: words.soundHere,
            symbol: DishSymbol.soundIdle,
            destructive: false
        ))
    }
    if pc.soundSupported, placement != .none, audioHere || soundOffEverywhere {
        actions.append(RowActionItem(
            action: .soundWithScreen(pcId: pc.id),
            title: words.soundWithTheScreen,
            symbol: DishSymbol.soundActive,
            destructive: false
        ))
    }
    if placement != .none || audioHere {
        actions.append(RowActionItem(action: .stop(pcId: pc.id), title: words.stopAction, symbol: DishSymbol.stop, destructive: false))
    }
    return actions
}

private func playCardDetail(_ connection: ConnectionFact?, words: L10n) -> String {
    guard let connection else { return "" }
    let kindLabel = connection.satelliteVersion.map(words.satelliteVersion) ?? words.setupSatellite
    return [kindLabel, connection.address].filter { !$0.isEmpty }.joined(separator: lineSeparator)
}
