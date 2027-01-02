// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// What a PC card's buttons and D-49 context menu do: Open navigates to the
/// PC's detail page, Pair (and Re-pair) opens the sheet, Connect reaches for
/// the PC, Reconnect brings one that stopped responding back, Cancel stops a
/// reach, Disconnect closes its session, Open mouse opens pointer control, and
/// Forget drops the PC once confirmed.
enum ConnectionRowAction: Hashable, Sendable {
    case open(id: String)
    case pair(serverId: String)
    case connect(id: String)
    case reconnect(id: String)
    case cancel(id: String)
    case disconnect(id: String)
    case wake(id: String)
    case cancelWake(id: String)
    case forget(id: String)
    case openMouse(id: String)
    case updateDish
}

/// Persistent network status banner driven by NWPathMonitor.
struct NetworkBannerState: Equatable {
    let tone: MessageTone
    let title: String
    let detail: String
}

/// Maps `NetworkPathStatus` to an inline warning banner when offline or cellular-only.
func networkBannerState(_ status: NetworkPathStatus, words: L10n = .app) -> NetworkBannerState? {
    switch status {
    case .wifi: nil
    case .cellular: NetworkBannerState(tone: .warning, title: words.onCellularWarning, detail: words.onCellularDetail)
    case .offline: NetworkBannerState(tone: .error, title: words.noNetworkConnection, detail: words.noNetworkConnectionDetail)
    }
}

/// A row's one button, when its state calls for one.
struct ConnectionRowButton: Equatable {
    let title: String
    let action: ConnectionRowAction
}

/// One PC row (D1): a paired row opens its page; a found or resting one
/// carries a button.
struct ConnectionRowState: Equatable, Identifiable {
    let id: String
    let symbol: String
    let name: String
    let line: String
    /// The error colour while the line words a failure.
    let lineColor: Color
    let mark: StatusMark
    /// Nil while the row needs no button: a paired PC whose session is up,
    /// or one being reached for.
    let button: ConnectionRowButton?
    /// The PC's page; nil for a PC Dish has not paired with.
    let page: Page?
    /// The long-press menu and the swipes.
    let actions: RowActionsState<ConnectionRowAction>
    /// What Forget This PC asks first; nil for a PC Dish has not paired with.
    let forget: ForgetPcState?
}

/// PAIRED and its fluid PC cards.
struct PairedSectionState: Equatable {
    let title: String
    let cards: [PcCardState]
}

/// Quiet unboxed idle copy shown under `Found on network` when paired PCs exist
/// and no new PCs were found while idle (D-84.4).
struct FoundIdleState: Equatable {
    let message: String
    let getSatellite: PageLink
}

/// Found PCs or the quiet idle message below paired PCs.
struct FoundSectionState: Equatable {
    let title: String
    let cards: [PcCardState]
    let idle: FoundIdleState?
}

/// Inline explain-then-ask Local Network primer shown on Connections before priming (D-83).
struct ConnectionsPrimerState: Equatable {
    let symbol: String
    let title: String
    let body: String
    let continueTitle: String
    let customConnectionTitle: String
}

/// 0-PC empty discovery canvas inside `ConnectionsPage` when neither paired nor found PCs exist (D-84.4).
struct ConnectionsEmptyState: Equatable {
    let title: String?
    let body: String
    let getSatellite: PageLink
}

/// The calm denied recovery banner (when denied), inline primer (when unprimed),
/// unboxed empty canvas (when 0 PCs), unified PC sections, and footnote.
struct ConnectionsListState: Equatable {
    let searching: String?
    /// Calm recovery banner at the top when Local Network is denied, keeping paired PCs visible below.
    let denied: NetworkDeniedState?
    /// Inline explain-then-ask Local Network primer when status is unknown and not yet primed.
    let primer: ConnectionsPrimerState?
    /// Non-nil when primed, not denied, and paired and found are both empty.
    let empty: ConnectionsEmptyState?
    /// Nil while nothing is paired.
    let paired: PairedSectionState?
    /// Shown for found PCs or an idle result alongside paired PCs.
    let found: FoundSectionState?
    let customConnection: String
    let getSatellite: PageLink
    let footnote: String
    let showsFootnote: Bool
}

/// D3: Local Network is off; recovery card stays at top while paired PCs and Moonlight hosts remain visible.
struct NetworkDeniedState: Equatable {
    let title: String
    let body: String
    let openSettings: String
    /// Dish's page in the Settings app; nil hides the button.
    let settingsURL: URL?
    let caption: String
}

/// What the Connections tab shows under its title.
enum ConnectionsContent: Equatable {
    case list(ConnectionsListState)
}

/// The Connections tab: its title, the toolbar's Custom connection & Scan again,
/// optional NWPathMonitor network banner, and the content.
struct ConnectionsPageState: Equatable {
    let title: String
    let add: String
    /// Scan again, available on both compact stack and split toolbars.
    let scan: String
    let scanEnabled: Bool
    let networkBanner: NetworkBannerState?
    let content: ConnectionsContent
}

/// `facts.now` words an offline PC's last sighting; `settingsURL` is where
/// Open Settings goes. `deduplicated` lists one host per PC found, so a PC
/// that answers as Satellite and as Moonlight has one card.
func connectionsPageState(
    facts: ConnectionsFacts,
    settingsURL: URL?,
    deduplicated: [DeduplicatedHost] = [],
    words: L10n = .app
) -> ConnectionsPageState {
    DishSignpost.interval("Mapper.connectionsPageState") {
        let allowedIds = Set(deduplicated.map(\.id))
        let coveredIps = Set(deduplicated.map(\.ip))
        let filteredFacts: ConnectionsFacts = if !allowedIds.isEmpty {
            ConnectionsFacts(
                paired: facts.paired,
                found: facts.found.filter { allowedIds.contains($0.id) || !coveredIps.contains($0.address) },
                scanning: facts.scanning,
                localNetwork: facts.localNetwork,
                localNetworkPrimed: facts.localNetworkPrimed,
                now: facts.now,
                addedByAddress: facts.addedByAddress,
                addedMoonlightByAddress: facts.addedMoonlightByAddress,
                networkPath: facts.networkPath
            )
        } else {
            facts
        }
        return ConnectionsPageState(
            title: tabTitle(.connections, words: words),
            add: words.customConnection,
            scan: words.scanAgain,
            scanEnabled: canScan(filteredFacts),
            networkBanner: networkBannerState(filteredFacts.networkPath, words: words),
            content: .list(connectionsList(filteredFacts, settingsURL: settingsURL, now: filteredFacts.now, words: words))
        )
    }
}

private func canScan(_ facts: ConnectionsFacts) -> Bool {
    facts.localNetworkPrimed && facts.localNetwork != .denied
}

func networkDenied(settingsURL: URL?, words: L10n) -> NetworkDeniedState {
    NetworkDeniedState(
        title: words.cantSeeYourNetwork,
        body: words.cantSeeYourNetworkBody,
        openSettings: words.openSettings,
        settingsURL: settingsURL,
        caption: words.localNetworkSettingsPath
    )
}

private func connectionsList(
    _ facts: ConnectionsFacts,
    settingsURL: URL?,
    now: Date,
    words: L10n
) -> ConnectionsListState {
    let denied = facts.localNetwork == .denied ? networkDenied(settingsURL: settingsURL, words: words) : nil
    let needsPrimer = facts.localNetwork == .unknown && !facts.localNetworkPrimed
    let primer: ConnectionsPrimerState? = if needsPrimer {
        ConnectionsPrimerState(
            symbol: DishSymbol.wifi,
            title: words.letDishFindYourPC,
            body: words.homePrimerBody,
            continueTitle: words.setupContinue,
            customConnectionTitle: words.customConnection
        )
    } else {
        nil
    }
    let isZeroPCs = facts.paired.isEmpty && facts.found.isEmpty
    let isSearching = facts.scanning && canScan(facts) && facts.networkPath != .offline
    let searchLabel = isZeroPCs ? words.lookingForPCsOnYourNetwork : words.searching
    let satelliteLink = PageLink(title: words.getSatellite, url: DishLinks.satellite)
    let empty: ConnectionsEmptyState? = if isZeroPCs, denied == nil, primer == nil {
        ConnectionsEmptyState(
            title: isSearching ? nil : words.connectionsNoPCsFoundYet,
            body: words.installSatelliteOrMoonlight,
            getSatellite: satelliteLink
        )
    } else {
        nil
    }
    let showIdle = !facts.paired.isEmpty && denied == nil && primer == nil && !isSearching
    let found = foundSection(facts, showIdle: showIdle, satelliteLink: satelliteLink, now: now, words: words)
    return ConnectionsListState(
        searching: isSearching ? searchLabel : nil,
        denied: denied,
        primer: primer,
        empty: empty,
        paired: pairedSection(facts.paired, now: now, words: words),
        found: found,
        customConnection: words.customConnection,
        getSatellite: satelliteLink,
        footnote: words.connectionsFootnote,
        showsFootnote: empty == nil && found?.idle == nil
    )
}

private func pairedSection(_ paired: [ConnectionFact], now: Date, words: L10n) -> PairedSectionState? {
    guard !paired.isEmpty else { return nil }
    return PairedSectionState(
        title: words.paired,
        cards: paired.map { pcCardState($0, now: now, paired: true, words: words) }
    )
}

private func foundSection(
    _ facts: ConnectionsFacts,
    showIdle: Bool,
    satelliteLink: PageLink,
    now: Date,
    words: L10n
) -> FoundSectionState? {
    guard !facts.found.isEmpty || showIdle else { return nil }
    let idle: FoundIdleState? = if facts.found.isEmpty {
        FoundIdleState(message: words.noNewPCsFound, getSatellite: satelliteLink)
    } else {
        nil
    }
    return FoundSectionState(
        title: words.foundOnNetwork,
        cards: facts.found.map { pcCardState($0, now: now, paired: false, words: words) },
        idle: idle
    )
}

func connectionRow(_ connection: ConnectionFact, now: Date, paired: Bool = false, words: L10n = .app) -> ConnectionRowState {
    ConnectionRowState(
        id: connection.id,
        symbol: connectionSymbol(connection.kind),
        name: connectionTitle(connection),
        line: connectionLine(connection, now: now, words: words),
        lineColor: connectionLineColor(connection),
        mark: connectionMark(connection),
        button: rowButton(connection, paired: paired, words: words),
        page: paired ? .pcDetail(id: connection.id) : nil,
        actions: connectionRowActions(connection, paired: paired, words: words),
        forget: paired ? forgetState(bound: connection.boundControllerIds.count, words: words) : nil
    )
}

/// D-49 3-group PC card context menu:
/// (1) `Open` (paired PCs only),
/// (2) state-available actions (hidden-never-dimmed: `Open mouse` when enabled on
///     online Satellite, `Disconnect`/`Reconnect`/`Cancel`/`Connect`, `Re-pair`
///     only when pairing is needed, `Update Dish` when required, or `Pair` for found PCs),
/// (3) destructive `Forget` in sentence case (paired PCs only).
func connectionRowActions(_ connection: ConnectionFact, paired: Bool, words: L10n = .app) -> RowActionsState<ConnectionRowAction> {
    guard paired else { return foundActions(connection.id, words: words) }
    let open = [RowActionItem(
        action: ConnectionRowAction.open(id: connection.id),
        title: words.open,
        symbol: RowActionSymbol.openDetail,
        destructive: false
    )]
    let actions = pairedMenuActions(connection, words: words)
    let forget = [RowActionItem(
        action: ConnectionRowAction.forget(id: connection.id),
        title: words.forget,
        symbol: RowActionSymbol.forget,
        destructive: true
    )]
    return RowActionsState(open: open, actions: actions, destructive: forget)
}

private func foundActions(_ id: String, words: L10n) -> RowActionsState<ConnectionRowAction> {
    let pair = RowActionItem(
        action: ConnectionRowAction.pair(serverId: id),
        title: words.pair,
        symbol: RowActionSymbol.pair,
        destructive: false
    )
    return RowActionsState(actions: [pair])
}

/// State-available actions for a paired PC (hidden-never-dimmed; `Re-pair` only
/// when pairing is needed; `Open mouse` when enabled on online Satellite).
private func pairedMenuActions(_ connection: ConnectionFact, words: L10n) -> [RowActionItem<ConnectionRowAction>] {
    if connection.notice == .dishUpdateRequired {
        return [RowActionItem(
            action: .updateDish,
            title: words.updateDish,
            symbol: DishSymbol.external,
            destructive: false
        )]
    }
    switch connection.state {
    case .online:
        return onlineMenuActions(connection, words: words)
    case .unsteady:
        return [
            RowActionItem(
                action: .reconnect(id: connection.id),
                title: words.reconnect,
                symbol: RowActionSymbol.connect,
                destructive: false
            ),
            disconnectMenuItem(connection.id, words: words)
        ]
    case .connecting:
        return [RowActionItem(
            action: .cancel(id: connection.id),
            title: words.cancel,
            symbol: RowActionSymbol.cancel,
            destructive: false
        )]
    case .offline:
        var items: [RowActionItem<ConnectionRowAction>] = [RowActionItem(
            action: .connect(id: connection.id),
            title: words.connect,
            symbol: RowActionSymbol.connect,
            destructive: false
        )]
        if connection.notice == .repairNeeded || connection.notice == .noSharedKey {
            items.append(repairMenuItem(connection.id, words: words))
        }
        return items
    case .needsPairing:
        return [repairMenuItem(connection.id, words: words)]
    }
}

private func onlineMenuActions(_ connection: ConnectionFact, words: L10n) -> [RowActionItem<ConnectionRowAction>] {
    var items: [RowActionItem<ConnectionRowAction>] = []
    if pcOpenMouseDisabledReason(connection, words: words) == nil {
        items.append(RowActionItem(
            action: .openMouse(id: connection.id),
            title: words.openMouse,
            symbol: DishSymbol.mouse,
            destructive: false
        ))
    }
    items.append(disconnectMenuItem(connection.id, words: words))
    return items
}

private func disconnectMenuItem(_ id: String, words: L10n) -> RowActionItem<ConnectionRowAction> {
    RowActionItem(
        action: .disconnect(id: id),
        title: words.disconnect,
        symbol: RowActionSymbol.disconnect,
        destructive: false
    )
}

private func repairMenuItem(_ id: String, words: L10n) -> RowActionItem<ConnectionRowAction> {
    RowActionItem(
        action: .pair(serverId: id),
        title: words.repair,
        symbol: RowActionSymbol.repair,
        destructive: false
    )
}

/// A PC's name, or its address when it never advertised one.
func connectionTitle(_ connection: ConnectionFact) -> String {
    connection.name.isEmpty ? connection.address : connection.name
}

/// Pair for a PC that wants a PIN, Connect for a paired one that rests,
/// Reconnect for one that stopped responding, and nothing while its
/// session is up or it is being reached for.
private func rowButton(_ connection: ConnectionFact, paired: Bool, words: L10n) -> ConnectionRowButton? {
    switch connection.state {
    case .online, .connecting: nil
    case .unsteady: paired ? ConnectionRowButton(title: words.reconnect, action: .reconnect(id: connection.id)) : nil
    case .offline: paired ? ConnectionRowButton(title: words.connect, action: .connect(id: connection.id)) : nil
    case .needsPairing: ConnectionRowButton(title: words.pair, action: .pair(serverId: connection.id))
    }
}

/// The Bluetooth rung of the fleet's ladder is Android's own gamepad
/// layer; no PC on iOS is one, so it draws as the client's own wire.
func connectionSymbol(_ kind: ConnectionKind) -> String {
    switch kind {
    case .satellite, .bluetooth: satelliteSymbol
    case .moonlight: "desktopcomputer"
    }
}

/// A row's second line: why the person's last attempt failed, else the
/// link with its latency and pads, that the PC stopped responding, that it
/// is being reached for, when it was last seen, or that it wants a PIN at
/// its address.
func connectionLine(_ connection: ConnectionFact, now: Date, words: L10n = .app) -> String {
    if let notice = connection.notice {
        return connectionFailureText(notice, name: connectionTitle(connection), words: words)
    }
    if connection.backendUnavailable {
        return dotted(words.virtualControllers, words.unavailable)
    }
    return stateLine(connection, now: now, words: words)
}

private func stateLine(_ connection: ConnectionFact, now: Date, words: L10n) -> String {
    switch connection.state {
    case let .online(latencyMs, controllers):
        [words.online, words.latency(latencyMs), words.controllerCount(controllers)].joined(separator: lineSeparator)
    case let .unsteady(_, controllers):
        [words.stoppedResponding, words.controllerCount(controllers)].joined(separator: lineSeparator)
    case .connecting: words.connecting
    case let .offline(lastSeen?): words.offlineSeen(relativeDay(lastSeen, now: now, words: words))
    case .offline(nil): words.offline
    case .needsPairing: words.needsPairingAt(connection.address)
    }
}

/// The line wears the error colour while it words a failure.
func connectionLineColor(_ connection: ConnectionFact) -> Color {
    guard connection.notice == nil else { return DishTheme.error }
    return connection.backendUnavailable ? DishTheme.warning : DishTheme.muted
}

/// The state's dot, the error's while a failure is worded, and the spinner
/// while the PC is being reached for.
func connectionMark(_ connection: ConnectionFact) -> StatusMark {
    guard connection.notice == nil else { return .dot(DishTheme.error) }
    if connection.backendUnavailable {
        return .dot(DishTheme.warning)
    }
    return stateMark(connection.state)
}

private func stateMark(_ state: ConnectionState) -> StatusMark {
    switch state {
    case .online: .dot(DishTheme.success)
    case .unsteady: .dot(DishTheme.error)
    case .connecting: .busy
    case .offline: .dot(DishTheme.muted)
    case .needsPairing: .dot(DishTheme.warning)
    }
}

/// "yesterday", "2 hours ago", in the catalog's language.
func relativeDay(_ date: Date, now: Date, words: L10n = .app) -> String {
    let formatter = CachedFormatters.relativeNamed(locale: words.catalog.locale)
    return formatter.localizedString(for: date, relativeTo: now)
}
