// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// One tab as the tab bar draws it.
struct TabItemState: Equatable, Identifiable {
    let tab: Tab
    let title: String
    let symbol: String
    /// Nil when there is nothing to call out.
    let badge: Int?

    var id: Tab {
        tab
    }

    /// The count `badge(_:)` takes, where zero draws nothing.
    var badgeCount: Int {
        badge ?? 0
    }
}

/// One PC row inside an expanded multi-PC session accessory (S2–S8).
struct SessionBarEntryState: Equatable, Identifiable {
    let id: String
    let pcName: String
    let line: String
    let lineColor: Color
    let mark: StatusMark
    let openMouseTitle: String?
    let reconnectTitle: String?
}

/// Multi-PC session accessory state (S2–S8): collapsed summary plus expandable
/// in-place per-PC rows, per-PC Reconnect/Open mouse, and grouped Reconnect N PCs.
struct MultiSessionBarState: Equatable {
    let title: String
    let line: String
    let shortLine: String
    let lineColor: Color
    let hasProblems: Bool
    let reconnectAllTitle: String?
    let dimTitle: String
    let expandTitle: String
    let collapseTitle: String
    let entries: [SessionBarEntryState]
}

/// The session accessory: the live link(s) on every tab (S0–S8, zero mic chip).
enum SessionBarState: Equatable {
    /// S1: single streaming PC (`openMouse` present on Protocol v5 or when a pad is bound).
    case streaming(pcName: String, line: String, shortLine: String, dim: String, openMouse: String?, connectionId: String)
    /// Single PC that stopped answering: the warning line and Reconnect.
    case problem(pcName: String, line: String, reconnect: String, connectionId: String)
    /// Single PC being reached for: the spinner and its line, no button.
    case reconnecting(pcName: String, line: String)
    /// S2–S8: two or more live sessions with collapsed summary and expandable per-PC list.
    case multi(MultiSessionBarState)
}

/// The whole, for a test that holds one.
func tabItems(facts: ShellFacts, words: L10n = .app) -> [TabItemState] {
    tabItems(sessions: facts.sessions, paired: facts.paired, words: words)
}

/// Single-session convenience wrapper.
func tabItems(session: SessionFact?, paired: [ConnectionFact], words: L10n = .app) -> [TabItemState] {
    tabItems(sessions: session.map { [$0] } ?? [], paired: paired, words: words)
}

/// `sessions` and `paired` carry the Connections badge across all live PCs.
func tabItems(sessions: [SessionFact], paired: [ConnectionFact], words: L10n = .app) -> [TabItemState] {
    Tab.allCases.map { tab in
        TabItemState(
            tab: tab,
            title: tabTitle(tab, words: words),
            symbol: tabSymbol(tab),
            badge: tabBadge(tab, sessions: sessions, paired: paired)
        )
    }
}

/// Tab bar items keyed solely by precomputed `connectionsBadge` so `ShellView`'s
/// root `TabView` avoids observing volatile session latency fields while scrolling.
func shellTabItems(connectionsBadge: Int, words: L10n = .app) -> [TabItemState] {
    Tab.allCases.map { tab in
        TabItemState(
            tab: tab,
            title: tabTitle(tab, words: words),
            symbol: tabSymbol(tab),
            badge: tab == .connections && connectionsBadge > 0 ? connectionsBadge : nil
        )
    }
}

func tabTitle(_ tab: Tab, words: L10n = .app) -> String {
    switch tab {
    case .home: words.home
    case .controllers: words.controllers
    case .connections: words.connections
    case .settings: words.settings
    }
}

/// A pushed page's title, worded in one place (NavigationCoverageTests).
func pageTitle(_ page: Page, words: L10n = .app) -> String {
    switch page {
    case .deviceName: words.nameOnYourPC
    case .controller: words.controller
    case .editBinding: words.editBinding
    case .pcDetail: words.pc
    case .help: words.helpAndFaq
    case .licenses: words.openSourceLicenses
    case .support: words.supportDish
    case .diagnostics: words.diagnostics
    case .deadZones: words.deadZones
    case .report(.problem): words.reportAProblem
    case .report(.question): words.askAQuestion
    case .bench: words.controllerTests
    }
}

func tabSymbol(_ tab: Tab) -> String {
    switch tab {
    case .home: "house"
    case .controllers: "gamecontroller"
    case .connections: satelliteSymbol
    case .settings: "gearshape"
    }
}

/// SF Symbols has no satellite; the antenna stands in for it on the tab,
/// the session accessory and a Satellite PC's row.
let satelliteSymbol = "antenna.radiowaves.left.and.right"

private func tabBadge(_ tab: Tab, sessions: [SessionFact], paired: [ConnectionFact]) -> Int? {
    switch tab {
    case .connections: connectionsBadge(sessions: sessions, paired: paired)
    case .home, .controllers, .settings: nil
    }
}

/// The satellite whose card the model opened, which the shell's pair sheet
/// follows; nil lowers the sheet.
func pairingSheetId(_ open: OpenPairing?) -> String? {
    open?.server.id
}

/// Single-session convenience wrapper for Connections badge.
func connectionsBadge(session: SessionFact?, paired: [ConnectionFact] = []) -> Int? {
    connectionsBadge(sessions: session.map { [$0] } ?? [], paired: paired)
}

/// What on Connections needs the person: any session PC that stopped
/// responding, and each paired PC whose key was revoked or whose last
/// attempt failed; nil while nothing does.
func connectionsBadge(sessions: [SessionFact], paired: [ConnectionFact] = []) -> Int? {
    let pcs = paired.filter(needsAttention)
    var counted = Set(pcs.map(\.id))
    var extra = 0
    for session in sessions where sessionNeedsAttention(session.phase) {
        if counted.insert(session.id).inserted {
            extra += 1
        }
    }
    let count = pcs.count + extra
    return count == 0 ? nil : count
}

private func sessionNeedsAttention(_ phase: SessionPhase?) -> Bool {
    switch phase {
    case .stoppedResponding, .failed: true
    case .streaming, .reconnecting, nil: false
    }
}

/// A paired PC whose key was revoked, whose acks falter, or whose last
/// attempt failed.
func needsAttention(_ pc: ConnectionFact) -> Bool {
    let revoked = pc.state == .needsPairing
    let failed = pc.notice != nil
    return revoked || failed || isUnsteady(pc.state)
}

private func isUnsteady(_ state: ConnectionState) -> Bool {
    switch state {
    case .unsteady: true
    case .online, .connecting, .offline, .needsPairing: false
    }
}

/// Multi-PC session bar mapper (S0–S8): returns nil for S0, single-PC bar for 1
/// session, and collapsed/expandable multi-PC bar for 2+ sessions.
func sessionBarState(
    sessions: [SessionFact],
    lowPower: LowPowerFact = .idle,
    words: L10n = .app
) -> SessionBarState? {
    if sessions.isEmpty {
        return nil
    }
    if sessions.count == 1, let only = sessions.first {
        return sessionBarState(only, lowPower: lowPower, words: words)
    }
    return multiSessionBar(sessions, lowPower: lowPower, words: words)
}

/// Single-PC session bar mapper; `lowPower` is the countdown whose last seconds
/// take the streaming line.
func sessionBarState(_ session: SessionFact?, lowPower: LowPowerFact = .idle, words: L10n = .app) -> SessionBarState? {
    guard let session else { return nil }
    switch session.phase {
    case .streaming:
        return streamingBar(session, lowPower: lowPower, words: words)
    case .stoppedResponding:
        return .problem(pcName: session.pcName, line: words.stoppedResponding, reconnect: words.reconnect, connectionId: session.id)
    case .reconnecting:
        return .reconnecting(pcName: session.pcName, line: words.connecting)
    case let .failed(failure):
        return .problem(
            pcName: session.pcName,
            line: connectionFailureText(failure, name: session.pcName, words: words),
            reconnect: words.reconnect,
            connectionId: session.id
        )
    }
}

private func streamingBar(_ session: SessionFact, lowPower: LowPowerFact, words: L10n) -> SessionBarState {
    let counts = [words.padCount(session.pads)] + [session.latencyMs.map(words.latency)].compactMap(\.self)
    let shortLine = counts.joined(separator: lineSeparator)
    let line = ([words.streaming] + counts).joined(separator: lineSeparator)
    let openMouse = session.canOpenMouse ? words.openMouse : nil
    guard let seconds = lowPower.countdown else {
        return .streaming(
            pcName: session.pcName,
            line: line,
            shortLine: shortLine,
            dim: words.dim,
            openMouse: openMouse,
            connectionId: session.id
        )
    }
    let countdown = words.lowPowerIn(seconds)
    return .streaming(
        pcName: session.pcName,
        line: countdown,
        shortLine: countdown,
        dim: words.dim,
        openMouse: openMouse,
        connectionId: session.id
    )
}

private func multiSessionBar(_ sessions: [SessionFact], lowPower: LowPowerFact, words: L10n) -> SessionBarState {
    let streamingCount = sessions.count(where: { $0.phase == .streaming })
    let problemCount = sessions.count(where: { sessionNeedsAttention($0.phase) })
    let totalPads = sessions.reduce(0) { $0 + $1.pads }
    let maxLatency = sessions.compactMap(\.latencyMs).max()
    let entries = sessions.map { sessionEntry($0, words: words) }
    let summary = multiSummaryLine(
        streamingCount: streamingCount,
        problemCount: problemCount,
        totalPads: totalPads,
        maxLatency: maxLatency,
        lowPower: lowPower,
        words: words
    )
    let reconnectTitle: String? = if problemCount >= 2 {
        words.reconnectPCs(problemCount)
    } else if problemCount == 1 {
        words.reconnect
    } else {
        nil
    }
    return .multi(MultiSessionBarState(
        title: words.pcCount(sessions.count),
        line: summary.line,
        shortLine: summary.shortLine,
        lineColor: problemCount > 0 ? DishTheme.error : DishTheme.muted,
        hasProblems: problemCount > 0,
        reconnectAllTitle: reconnectTitle,
        dimTitle: words.dim,
        expandTitle: words.expandSessions,
        collapseTitle: words.collapseSessions,
        entries: entries
    ))
}

private func multiSummaryLine(
    streamingCount: Int,
    problemCount: Int,
    totalPads: Int,
    maxLatency: Int?,
    lowPower: LowPowerFact,
    words: L10n
) -> (line: String, shortLine: String) {
    if problemCount > 0, streamingCount == 0 {
        let text = words.pcsDisconnected(problemCount)
        return (text, text)
    }
    if problemCount > 0 {
        let text = words.pcsStreamingDisconnected(streamingCount, problemCount)
        return (text, text)
    }
    if let seconds = lowPower.countdown {
        let countdown = words.lowPowerIn(seconds)
        return (countdown, countdown)
    }
    let parts = [words.padCount(totalPads)] + [maxLatency.map(words.latency)].compactMap(\.self)
    let joined = parts.joined(separator: lineSeparator)
    return (([words.streaming] + parts).joined(separator: lineSeparator), joined)
}

private func sessionEntry(_ session: SessionFact, words: L10n) -> SessionBarEntryState {
    switch session.phase {
    case .streaming:
        let counts = [words.padCount(session.pads)] + [session.latencyMs.map(words.latency)].compactMap(\.self)
        return SessionBarEntryState(
            id: session.id,
            pcName: session.pcName,
            line: counts.joined(separator: lineSeparator),
            lineColor: DishTheme.muted,
            mark: .dot(DishTheme.success),
            openMouseTitle: session.canOpenMouse ? words.openMouse : nil,
            reconnectTitle: nil
        )
    case .reconnecting:
        return SessionBarEntryState(
            id: session.id,
            pcName: session.pcName,
            line: words.connecting,
            lineColor: DishTheme.muted,
            mark: .busy,
            openMouseTitle: nil,
            reconnectTitle: nil
        )
    case .stoppedResponding:
        return SessionBarEntryState(
            id: session.id,
            pcName: session.pcName,
            line: words.stoppedResponding,
            lineColor: DishTheme.error,
            mark: .dot(DishTheme.error),
            openMouseTitle: nil,
            reconnectTitle: words.reconnect
        )
    case let .failed(failure):
        return SessionBarEntryState(
            id: session.id,
            pcName: session.pcName,
            line: connectionFailureText(failure, name: session.pcName, words: words),
            lineColor: DishTheme.error,
            mark: .dot(DishTheme.error),
            openMouseTitle: nil,
            reconnectTitle: words.reconnect
        )
    }
}

// MARK: - A tab's list beside its page, on a regular 2D viewport (D-80)

/// How a tab is drawn: one stack, or its list beside the page it opens.
enum TabLayout: Equatable {
    case stack
    case split
}

/// D-80 Law 2: two-pane `NavigationSplitView` master-detail requires BOTH a
/// regular width AND non-compact height (`height == .regular` and
/// `>= windowHeightCompact`), keeping landscape phones (including Pro Max
/// `932 × 430`) and short split views in single-pane push stacks.
func tabLayout(_ tab: Tab, window: WindowFacts) -> TabLayout {
    guard window.width == .regular, !window.isCompactHeight else { return .stack }
    return tabLayout(tab, width: window.width, height: window.height)
}

func tabLayout(_ tab: Tab, width: SizeClass, height: SizeClass = .regular) -> TabLayout {
    switch (tab, width, height) {
    case (.controllers, .regular, .regular), (.connections, .regular, .regular): .split
    case (.home, _, _), (.settings, _, _), (_, .compact, _), (_, _, .compact): .stack
    }
}

/// D-80 Law 2: root tabs switch to inline titles in `CompactHeight` (`< 480 pt`)
/// so top + bottom chrome stays within the 28% budget.
func rootTitleDisplayMode(compactHeight: Bool) -> NavigationBarItem.TitleDisplayMode {
    compactHeight ? .inline : .large
}

/// Split sidebars stay `16 pt` so 360 pt iPad columns preserve the 328 pt card
/// floor; full-width stacks on medium+ widths adopt `DishSpace.pageMedium` (`24 pt`).
func tabPageInset(layout: TabLayout, window: WindowFacts) -> CGFloat {
    switch layout {
    case .split: DishSpace.page
    case .stack: window.pageInset
    }
}

/// A split's list selects the page beside it; a stack's list selects
/// nothing, and its rows push.
func listSelection(_ selection: Binding<Page?>, layout: TabLayout) -> Binding<Page?>? {
    switch layout {
    case .stack: nil
    case .split: selection
    }
}

/// What a tap on a list's row does.
enum RowOpening: Equatable {
    /// A stack's row pushes its page, with a chevron.
    case push(Page)
    /// A split list's row is selected, and its page shows beside the list;
    /// `selected` while it is the one open.
    case select(Page, selected: Bool)
    /// A row with no page opens nothing.
    case inert
}

/// `selection` is the page a split's detail shows, which marks its row.
func rowOpening(_ page: Page?, layout: TabLayout, selection: Page? = nil) -> RowOpening {
    guard let page else { return .inert }
    switch layout {
    case .stack: return .push(page)
    case .split: return .select(page, selected: selection == page)
    }
}

/// True when `page` is non-nil and equals the currently open split detail page.
func isCardSelected(_ page: Page?, shown: Page?) -> Bool {
    guard let page else { return false }
    return page == shown
}

/// The column beside a split tab's list.
enum TabDetailState: Equatable {
    /// The page the list opened.
    case page(Page)
    /// Nothing opened yet: the invitation to pick one of the list's rows.
    case pick(title: String, symbol: String)
    /// Nothing opened, and the list has nothing to open.
    case blank
}

/// The whole, for a test that holds one.
func tabDetailState(_ tab: Tab, opened: Page?, facts: ShellFacts, words: L10n = .app) -> TabDetailState {
    tabDetailState(tab, opened: opened, controllers: facts.controllers, paired: facts.paired, words: words)
}

func tabDetailState(
    _ tab: Tab,
    opened: Page?,
    controllers: [ControllerFact],
    paired: [ConnectionFact],
    words: L10n = .app
) -> TabDetailState {
    guard let opened else { return detailInvitation(tab, controllers: controllers, paired: paired, words: words) }
    return .page(opened)
}

/// A controller Dish can read, or a paired PC, is a row that opens a page.
private func detailInvitation(_ tab: Tab, controllers: [ControllerFact], paired: [ConnectionFact], words: L10n) -> TabDetailState {
    switch tab {
    case .controllers:
        let somethingToOpen = controllers.contains(where: \.supported)
        return somethingToOpen ? .pick(title: words.pickAController, symbol: tabSymbol(.controllers)) : .blank
    case .connections:
        let somethingToOpen = !paired.isEmpty
        return somethingToOpen ? .pick(title: words.pickAPC, symbol: satelliteSymbol) : .blank
    case .home, .settings:
        return .blank
    }
}

/// The whole, for a test that holds one (M-7 union across all live sessions).
func idleTimerDisabled(facts: ShellFacts) -> Bool {
    idleTimerDisabled(sessions: facts.sessions, preferences: facts.preferences)
}

/// M-7 multi-PC wake-lock union + D-91 moving-picture hold (lapses after 10 min still, never for sound alone).
func idleTimerDisabled(sessions: [SessionFact], preferences: PreferencesFacts, pictureHoldingAwake: Bool = false) -> Bool {
    pictureHoldingAwake || screenHeld(sessions: sessions, keepScreenOn: preferences.keepScreenOn)
}

/// Single-session convenience wrapper.
func idleTimerDisabled(session: SessionFact?, preferences: PreferencesFacts) -> Bool {
    screenHeld(session: session, keepScreenOn: preferences.keepScreenOn)
}

/// The scheme the Appearance setting forces; nil follows the system.
func colorScheme(for appearance: Appearance) -> ColorScheme? {
    switch appearance {
    case .system: nil
    case .light: .light
    case .dark: .dark
    }
}
