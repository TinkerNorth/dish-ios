// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// A tab: the root of its own navigation stack.
enum Tab: CaseIterable, Hashable {
    case home
    case controllers
    case connections
    case settings
}

/// A page pushed onto a tab's stack.
enum Page: Hashable {
    /// Settings › Name on your PC.
    case deviceName
    /// Controllers › a controller's own page, by its slot id.
    case controller(id: String)
    /// Dedicated Draft + Apply binding editor for a controller, optionally pre-targeting a PC.
    case editBinding(controllerId: String, preselectedPcId: String? = nil)
    /// Connections › a paired PC's page, by its connection id.
    case pcDetail(id: String)
    /// Home / PC › a paired PC's rich offline game library (`D-104`).
    case gameLibrary(pcId: String)
    /// Settings › Setup & help › Help & FAQ.
    case help
    /// Settings › About › Open source licenses.
    case licenses
    /// Support Dish: Settings › About and Support Dish.
    case support
    /// Settings › Diagnostics and support › Diagnostics.
    case diagnostics
    /// Controllers › a controller › Dead zones, by its slot id.
    case deadZones(id: String)
    /// Diagnostics › Report a problem, or Ask a question: one screen.
    case report(ReportStart)
    /// Diagnostics › a controller › Controller tests, by its slot id.
    case bench(id: String)
}

/// Which of Diagnostics' two entries opened the report.
enum ReportStart: Hashable {
    case problem
    case question
}

/// Where the setup cover opens.
enum SetupEntry: Hashable {
    /// The first run: the welcome, then the three steps.
    case firstRun
    /// "Add a controller": straight to the first step.
    case addController
    /// Settings › Setup guide: the welcome again.
    case guide
}

/// A full-screen cover over the tabs.
enum Cover: Hashable {
    case setup(SetupEntry)
    /// A play screen, in landscape.
    case play(PlayScreen)
}

/// A sheet over the tabs or the setup cover.
enum Sheet: Hashable {
    case pair(serverId: String)
    case addByAddress
    case addByAddressPrefilled(CustomConnectionPrefill)
    case lightningAdapter
    case gameDetail(pcId: String, appId: String)
    case playDestination(pcId: String)
    case castRemote(pcId: String)
    case multiStreamJoin(pcId: String, appId: String?)
    case streamRoster(pcId: String)
    case pairRelay(PairRelayPayload)
}

/// Who presents the sheet: the tabs while no cover is up, the setup cover
/// while it is. Nobody over play.
enum SheetHost: Equatable {
    case tabs
    case setup
}

enum NavigationEvent: Equatable {
    case select(Tab)
    /// Push onto the tab on screen.
    case push(Page)
    /// A tab's list opens one of its pages, alone on the tab's stack: the
    /// push from a phone's list, the page beside an iPad's.
    case show(Page, in: Tab)
    /// The page on top leaves: Forget popped the PC's page.
    case pop
    /// A tab's stack moved on its own: the back button, a swipe, a system pop.
    case pathChanged(Tab, [Page])
    case openSetup(SetupEntry)
    case setupEnded(SetupEnding)
    /// Open a play screen, or replace one with another.
    case openPlay(PlayScreen)
    /// The back button's way out.
    case closePlay
    /// The session accessory's Dim, or the low-power countdown ending: the
    /// dim lies over whatever is on screen.
    case dim
    /// A touch on the dimmed screen.
    case wake
    /// The system lowered the cover (a swipe down, a scene change).
    case coverDismissed
    /// Pair on a row, Re-pair on a PC's page, or Add a PC by address.
    case openSheet(Sheet)
    /// The sheet's explicit Cancel button.
    case closeSheet
    /// Interactive dismissal (swipe-down / iPad backdrop tap) of a `.pair` sheet:
    /// collapses the sheet while keeping the active pairing code & poll alive
    /// so `PcDetailPage` and the PC card continue surfacing the live 4-digit code.
    case collapsePairSheet
    /// Custom connection completed without needing a PIN sheet: closes `.addByAddress`.
    case addByAddressCompleted
    /// The model's pairing card opened on a satellite, or closed: the pair
    /// sheet follows it.
    case pairingChanged(serverId: String?)
    /// Siri, Spotlight or Shortcuts asked to connect to a paired PC.
    case connectTo(id: String)
}

enum NavigationEffect: Equatable {
    case markWelcomeComplete
    /// The model opens its setup walk at this entry.
    case startSetup(SetupEntry)
    /// The model drops its setup walk.
    case endSetup
    /// The model opens this play screen on the on-screen controller.
    case startPlay(PlayScreen)
    /// The model closes the play screen, releasing what it held.
    case endPlay
    /// The model files the operator request and opens its card.
    case beginPairing(serverId: String)
    /// The model closes its card: no poll and no typed PIN outlive the sheet.
    case cancelPairing(serverId: String)
    /// The model stops an in-flight Custom connection probe when the sheet closes.
    case cancelCustomConnection
    /// The model reaches for the PC.
    case connect(id: String)
}

struct NavigationState: Equatable {
    var tab = Tab.home
    var paths: [Tab: [Page]] = [:]
    var cover: Cover?
    var sheet: Sheet?
    /// The low-power dim, over whatever is on screen.
    var dimmed = false

    func path(of tab: Tab) -> [Page] {
        paths[tab] ?? []
    }

    /// The page a tab's list opened: beside the list on an iPad, the first
    /// page pushed on a phone.
    func opened(in tab: Tab) -> Page? {
        path(of: tab).first
    }
}

struct NavigationStep: Equatable {
    let state: NavigationState
    let effects: [NavigationEffect]
}

/// The shell's one navigation rule: each tab keeps its own stack, a tap on
/// the tab on screen unwinds it, a page pushes onto it, a list's page
/// stands alone on it, setup and play cover everything, a cover replacing
/// another ends it, a sheet rises over the tabs or the setup cover and goes
/// with them, the dim lies over whatever is on screen, and leaving setup by
/// any road lands on Controllers.
func reduceNavigation(_ state: NavigationState, _ event: NavigationEvent) -> NavigationStep {
    switch event {
    case let .select(tab): selected(state, tab)
    case let .push(page): pushed(state, page)
    case let .show(page, tab): shown(state, page, in: tab)
    case .pop: popped(state)
    case let .pathChanged(tab, path): pathMoved(state, tab, path)
    case let .openSetup(entry): setupOpened(state, entry)
    case let .setupEnded(ending): setupLeft(state, ending)
    case let .openPlay(screen): playOpened(state, screen)
    case .closePlay: playClosed(state)
    case .dim: dimmed(state)
    case .wake: woken(state)
    case .coverDismissed: coverLowered(state)
    case let .openSheet(sheet): sheetOpened(state, sheet)
    case .closeSheet: sheetDropped(state)
    case .collapsePairSheet: pairSheetCollapsed(state)
    case .addByAddressCompleted: addByAddressDismissed(state)
    case let .pairingChanged(serverId): pairingChanged(state, serverId)
    case let .connectTo(id): connectedTo(state, id)
    }
}

/// True when `page` is the guarded `EditBindingPage` for `controllerId`.
func isGuardedEditBinding(_ page: Page, controllerId: String) -> Bool {
    if case let .editBinding(id, _) = page {
        return id == controllerId
    }
    return false
}

/// True when `event` would unwind, pop, or replace a dirty `EditBindingPage` draft (`N-14`).
func shouldBlockNavigation(from state: NavigationState, guardedControllerId: String?, event: NavigationEvent) -> Bool {
    guard let id = guardedControllerId else { return false }
    let containsGuarded: ([Page]) -> Bool = { $0.contains { isGuardedEditBinding($0, controllerId: id) } }
    switch event {
    case let .select(tab):
        return state.tab == tab && containsGuarded(state.path(of: tab))
    case let .show(page, tab):
        return containsGuarded(state.path(of: tab)) && !isGuardedEditBinding(page, controllerId: id)
    case let .pathChanged(tab, path):
        return containsGuarded(state.path(of: tab)) && !containsGuarded(path)
    case .pop:
        return state.path(of: state.tab).last.map { isGuardedEditBinding($0, controllerId: id) } ?? false
    case .connectTo:
        return state.cover == nil && containsGuarded(state.path(of: .connections))
    case .push, .openSetup, .setupEnded, .openPlay, .closePlay, .dim, .wake,
         .coverDismissed, .openSheet, .closeSheet, .collapsePairSheet, .addByAddressCompleted, .pairingChanged:
        return false
    }
}

/// True when a Setup walk has moved past Stage 1 (`Input`), so external deep
/// links must confirm before abandoning the user's progress (`D-86` Rule 4).
func isSetupWalkPastStageOne(_ setup: SetupState?) -> Bool {
    guard let stepNumber = setup?.stepNumber else { return false }
    return stepNumber > 1
}

/// Who presents the sheet in this state; nobody over play.
func sheetHost(_ state: NavigationState) -> SheetHost? {
    switch state.cover {
    case nil: .tabs
    case .setup: .setup
    case .play: nil
    }
}

/// Whether a play cover rises or falls between two states. The play
/// screens turn the window, and the cover's own slide fighting that turn is
/// what the store leaves out.
func playCoverMoves(from before: Cover?, to after: Cover?) -> Bool {
    isPlayCover(before) != isPlayCover(after)
}

func isPlayCover(_ cover: Cover?) -> Bool {
    switch cover {
    case .play: true
    case .setup, nil: false
    }
}

/// Whether the low-power countdown may run: while the dim is not up. It
/// rises over whatever is on screen, a cover or a sheet included.
func dimAllowed(_ state: NavigationState) -> Bool {
    !state.dimmed
}

/// The sheet `host` presents: the one on screen while it is the host.
func presentedSheet(_ state: NavigationState, by host: SheetHost) -> Sheet? {
    sheetHost(state) == host ? state.sheet : nil
}

/// A tap on the tab on screen pops it to its root, as iOS does.
private func selected(_ state: NavigationState, _ tab: Tab) -> NavigationStep {
    var next = state
    let reselected = state.tab == tab
    if reselected {
        next.paths[tab] = []
    }
    next.tab = tab
    return NavigationStep(state: next, effects: [])
}

private func pushed(_ state: NavigationState, _ page: Page) -> NavigationStep {
    var next = state
    next.paths[state.tab] = state.path(of: state.tab) + [page]
    return NavigationStep(state: next, effects: [])
}

/// A list's page stands alone on its tab: a second row replaces the first
/// rather than stacking on it, and takes what was pushed over it along.
private func shown(_ state: NavigationState, _ page: Page, in tab: Tab) -> NavigationStep {
    var next = state
    next.paths[tab] = [page]
    return NavigationStep(state: next, effects: [])
}

private func popped(_ state: NavigationState) -> NavigationStep {
    let path = state.path(of: state.tab)
    guard !path.isEmpty else { return NavigationStep(state: state, effects: []) }
    var next = state
    next.paths[state.tab] = Array(path.dropLast())
    return NavigationStep(state: next, effects: [])
}

private func pathMoved(_ state: NavigationState, _ tab: Tab, _ path: [Page]) -> NavigationStep {
    var next = state
    next.paths[tab] = path
    return NavigationStep(state: next, effects: [])
}

/// A cover rising takes the sheet with it.
private func covered(_ state: NavigationState, _ cover: Cover) -> NavigationStep {
    let lowered = sheetDropped(state)
    var next = lowered.state
    next.cover = cover
    return NavigationStep(state: next, effects: lowered.effects)
}

/// Setup replaces whatever covered the tabs, and the model starts its walk
/// at the entry asked for.
private func setupOpened(_ state: NavigationState, _ entry: SetupEntry) -> NavigationStep {
    let raised = covered(state, .setup(entry))
    return NavigationStep(state: raised.state, effects: raised.effects + ended(state.cover, by: .setup(entry)) + [.startSetup(entry)])
}

/// A play screen replaces whatever covered the tabs; from another play
/// screen it is one screen replacing another, under the same cover.
private func playOpened(_ state: NavigationState, _ screen: PlayScreen) -> NavigationStep {
    let raised = covered(state, .play(screen))
    return NavigationStep(state: raised.state, effects: raised.effects + ended(state.cover, by: .play(screen)) + [.startPlay(screen)])
}

private func playClosed(_ state: NavigationState) -> NavigationStep {
    guard case .play = state.cover else { return NavigationStep(state: state, effects: []) }
    var next = state
    next.cover = nil
    return NavigationStep(state: next, effects: [.endPlay])
}

/// What the model must end when `next` replaces `cover`: a walk or a play
/// screen covered by something else. A cover of the same kind carries on.
private func ended(_ cover: Cover?, by next: Cover) -> [NavigationEffect] {
    switch (cover, next) {
    case (.setup, .setup), (.play, .play): []
    case (.setup, _): [.endSetup]
    case (.play, _): [.endPlay]
    case (nil, _): []
    }
}

/// Both roads out of setup land on Home and complete the welcome, or
/// it would rise again on the next launch; a sheet over the cover goes too.
private func setupLeft(_ state: NavigationState, _ ending: SetupEnding) -> NavigationStep {
    guard case .setup = state.cover else { return NavigationStep(state: state, effects: []) }
    let lowered = sheetDropped(state)
    var next = lowered.state
    next.cover = nil
    next.tab = .home
    switch ending {
    case .bound, .skipped: return NavigationStep(state: next, effects: lowered.effects + [.endSetup, .markWelcomeComplete])
    }
}

/// The dim lies over whatever is on screen, a cover or a sheet included,
/// and moves nothing under it.
private func dimmed(_ state: NavigationState) -> NavigationStep {
    guard !state.dimmed else { return NavigationStep(state: state, effects: []) }
    var next = state
    next.dimmed = true
    return NavigationStep(state: next, effects: [])
}

private func woken(_ state: NavigationState) -> NavigationStep {
    guard state.dimmed else { return NavigationStep(state: state, effects: []) }
    var next = state
    next.dimmed = false
    return NavigationStep(state: next, effects: [])
}

/// A cover the system lowered ends what it showed: setup as a skip, play
/// as a close.
private func coverLowered(_ state: NavigationState) -> NavigationStep {
    switch state.cover {
    case .setup: setupLeft(state, .skipped)
    case .play: playClosed(state)
    case nil: NavigationStep(state: state, effects: [])
    }
}

/// A sheet rises over the tabs or the setup cover, never over play; Pair
/// begins the pairing in the model.
private func sheetOpened(_ state: NavigationState, _ sheet: Sheet) -> NavigationStep {
    guard sheetHost(state) != nil else { return NavigationStep(state: state, effects: []) }
    var next = state
    next.sheet = sheet
    return NavigationStep(state: next, effects: begun(sheet))
}

private func begun(_ sheet: Sheet) -> [NavigationEffect] {
    switch sheet {
    case let .pair(serverId): [.beginPairing(serverId: serverId)]
    case .addByAddress, .addByAddressPrefilled, .lightningAdapter, .gameDetail,
         .playDestination, .castRemote, .multiStreamJoin, .streamRoster, .pairRelay: []
    }
}

/// The sheet goes, and a pair sheet's pairing is cancelled with it.
private func sheetDropped(_ state: NavigationState) -> NavigationStep {
    var next = state
    next.sheet = nil
    return NavigationStep(state: next, effects: cancelled(state.sheet))
}

/// Interactive dismissal of `.pair` lowers the modal without cancelling the
/// in-flight pairing attempt so the inline code banner stays live.
private func pairSheetCollapsed(_ state: NavigationState) -> NavigationStep {
    guard case .pair = state.sheet else { return sheetDropped(state) }
    var next = state
    next.sheet = nil
    return NavigationStep(state: next, effects: [])
}

/// Custom connection succeeded for an already-paired host; drops `.addByAddress` without disturbing any other sheet.
private func addByAddressDismissed(_ state: NavigationState) -> NavigationStep {
    switch state.sheet {
    case .addByAddress, .addByAddressPrefilled:
        var next = state
        next.sheet = nil
        return NavigationStep(state: next, effects: [])
    case .pair, .lightningAdapter, .gameDetail, .playDestination, .castRemote, .multiStreamJoin, .streamRoster, .pairRelay, nil:
        return NavigationStep(state: state, effects: [])
    }
}

private func cancelled(_ sheet: Sheet?) -> [NavigationEffect] {
    switch sheet {
    case let .pair(serverId): [.cancelPairing(serverId: serverId)]
    case .addByAddress, .addByAddressPrefilled: [.cancelCustomConnection]
    case .lightningAdapter, .gameDetail, .playDestination, .castRemote, .multiStreamJoin, .streamRoster, .pairRelay, nil: []
    }
}

/// The model's card opened: the pair sheet shows it, in place of an address
/// sheet whose PC asked for a PIN. The card closed, paired or cancelled in
/// the model: the pair sheet lowers with nothing left to cancel.
private func pairingChanged(_ state: NavigationState, _ serverId: String?) -> NavigationStep {
    var next = state
    switch serverId {
    case let serverId?: next.sheet = pairSheetRaised(state, serverId: serverId)
    case nil: next.sheet = pairSheetLowered(state.sheet)
    }
    return NavigationStep(state: next, effects: [])
}

private func pairSheetRaised(_ state: NavigationState, serverId: String) -> Sheet? {
    sheetHost(state) == nil ? state.sheet : .pair(serverId: serverId)
}

private func pairSheetLowered(_ sheet: Sheet?) -> Sheet? {
    switch sheet {
    case .pair: nil
    case .addByAddress, .addByAddressPrefilled, .lightningAdapter, .gameDetail,
         .playDestination, .castRemote, .multiStreamJoin, .streamRoster, .pairRelay, nil: sheet
    }
}

/// An intent's Connect to PC: the model reaches for the PC, and while the
/// tabs are on screen the PC's page shows alone on Connections, the dim
/// lifting and a sheet going. Under play or setup nothing moves.
private func connectedTo(_ state: NavigationState, _ id: String) -> NavigationStep {
    let reach = NavigationEffect.connect(id: id)
    switch state.cover {
    case .setup, .play: return NavigationStep(state: state, effects: [reach])
    case nil: return pcPageShown(state, id, then: reach)
    }
}

/// The PC's page alone on Connections, the dim lifted and any unrelated sheet
/// dropped. An active `.pair` sheet for this exact PC stays raised so navigating
/// to `PcDetailPage` never tears down the user's visible 4-digit pairing code.
private func pcPageShown(_ state: NavigationState, _ id: String, then reach: NavigationEffect) -> NavigationStep {
    if case let .pair(serverId) = state.sheet, serverId == id {
        var next = state
        next.cover = nil
        next.dimmed = false
        next.tab = .connections
        next.paths[.connections] = [.pcDetail(id: id)]
        return NavigationStep(state: next, effects: [reach])
    }
    let lowered = sheetDropped(state)
    var next = lowered.state
    next.cover = nil
    next.dimmed = false
    next.tab = .connections
    next.paths[.connections] = [.pcDetail(id: id)]
    return NavigationStep(state: next, effects: lowered.effects + [reach])
}
