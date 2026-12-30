// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// The four tabs (Home, Controllers, Connections, Settings), each its own stack,
/// the multi-PC session accessory on every tab while a session is up, the sheets
/// over the tabs, modal-aware notification toasts, and the covers over all of it.
/// On an iPad the tabs open into a sidebar, Home lays out a 2-column fluid grid,
/// and Controllers and Connections draw their list beside the page it opens.
struct ShellView: View {
    var body: some View {
        ShellTabsHost()
            .overlay(alignment: .top) { ToastHostLayer() }
            .background { ShellObserversLayer() }
            .dimLayer()
    }
}

/// Isolates `TabView` root observation to structural session presence and badge counts,
/// preventing 1 Hz heartbeat latency ticks from invalidating active tabs while scrolling (D-82).
private struct ShellTabsHost: View {
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        TabView(selection: navigation.tab) {
            ForEach(shellTabItems(connectionsBadge: connectionsStore.connectionsBadgeCount)) { item in
                SwiftUI.Tab(item.title, systemImage: item.symbol, value: item.tab) {
                    TabStack(tab: item.tab)
                }
                .badge(item.badgeCount)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(SessionAccessoryHost(hasLiveSession: connectionsStore.hasLiveSession))
        .modifier(DirtyLeaveGuardModifier(host: .tabs))
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}

/// Leaf observer for transient D-71 notification toasts.
private struct ToastHostLayer: View {
    @Environment(ControllersStore.self) private var controllersStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        NotificationToastHost(toast: navigation.activeToast, onUndo: undoToast, onDismiss: navigation.dismissToast)
            .sensoryFeedback(.success, trigger: toastSuccessTrigger(navigation.activeToast)) { _, id in id != nil }
    }

    private func undoToast(_ toast: ToastMessage) {
        navigation.dismissToast()
        if !toast.undoAutoBoundSlotIds.isEmpty {
            controllersStore.undoAutoBoundControllers(toast.undoAutoBoundSlotIds)
            return
        }
        if let slotId = toast.undoSlotId, let connectionId = toast.undoConnectionId {
            controllersStore.bind(slotId: slotId, to: connectionId)
        }
    }
}

/// Leaf observer for sheets, covers, pairing prompts, screen events, and low-power dim trigger.
private struct ShellObserversLayer: View {
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(ControllersStore.self) private var controllersStore
    @Environment(PlaySessionStore.self) private var playStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        EmptyView()
            .sheet(item: navigation.tabsSheet) { ShellSheet(sheet: $0) }
            .fullScreenCover(item: navigation.cover) { _ in ShellCover() }
            .onChange(of: connectionsStore.activePairingSheetId, initial: true) { _, serverId in pairingChanged(serverId) }
            .onChange(of: settingsStore.lowPowerDue) { _, due in lowPowerMoved(due) }
            .onChange(of: playStore.pendingScreenEvent) { _, envelope in handleScreenEvent(envelope) }
            .onChange(of: dimAllowed(navigation.state), initial: true) { _, allowed in settingsStore.setDimAllowed(allowed) }
            .onChange(of: navigation.state.dimmed, initial: true) { _, dimmed in connectionsStore.setDimCoverActive(dimmed) }
            .onChange(of: isPlayCover(navigation.state.cover), initial: true) { _, active in connectionsStore.setPlayCoverActive(active) }
            .sensoryFeedback(.impact(flexibility: .soft), trigger: navigation.state.dimmed)
    }

    private func lowPowerMoved(_ due: Bool) {
        guard due else { return }
        navigation.send(.dim)
        settingsStore.lowPowerHandled()
    }

    private func pairingChanged(_ serverId: String?) {
        navigation.send(.pairingChanged(serverId: serverId))
    }

    private func handleScreenEvent(_ envelope: ScreenEventEnvelope?) {
        guard let envelope else { return }
        playStore.consumeScreenEvent(envelope.id)
        switch envelope.event {
        case let .openPictureSurface(pcId):
            navigation.send(.openPlay(playStore.defaultPlayScreenForPicture(on: pcId)))
        case .closePictureSurface:
            if isPlayCover(navigation.state.cover) {
                navigation.send(.closePlay)
            }
        case let .soundEnded(_, pcName, reason):
            let msg = reason == .adminStopped
                ? L10n.app.stoppedOnPcMessage(pcName)
                : soundEndedMessage(for: reason)
            navigation.showToast(ToastMessage(message: msg, tone: .notice))
        case let .controllersAutoBound(_, pcName, slotIds):
            let names = controllersStore.controllerNames(for: slotIds)
            navigation.showToast(ToastMessage(
                message: autoBoundToastMessage(names: names, pcName: pcName),
                tone: .success,
                actionTitle: L10n.app.undo,
                undoAutoBoundSlotIds: slotIds
            ))
        case .pictureFailed:
            navigation.showToast(ToastMessage(message: L10n.app.couldntShowTheScreen, tone: .notice))
        case .soundFailed, .nothingPlayable:
            navigation.showToast(ToastMessage(message: L10n.app.couldntPlayTheSound, tone: .notice))
        case let .castTargetGone(_, _, targetName):
            navigation.showToast(ToastMessage(message: L10n.app.castTargetUnavailable(targetName), tone: .notice))
        case let .multiStreamFailed(pcId, code, fallbackDisplayId, _):
            if fallbackDisplayId != nil {
                navigation.send(.openSheet(.multiStreamJoin(pcId: pcId, appId: nil)))
            } else {
                navigation.showToast(ToastMessage(message: multiStreamErrorToast(code: code), tone: .notice))
            }
        }
    }

    private func multiStreamErrorToast(code: String) -> String {
        switch code {
        case ProtocolConstants.v8ErrorVirtualDisplayDriverOutdated:
            L10n.app.startNewScreenDriverOutdated
        case ProtocolConstants.v8ErrorVirtualDisplayDriverUnavailable:
            L10n.app.startNewScreenDriverMissing
        case ProtocolConstants.v8ErrorVirtualDisplayLimitReached,
             ProtocolConstants.v8ErrorStreamLimitReached,
             ProtocolConstants.v8ErrorCastLimitReached:
            L10n.app.virtualDisplayLimitReached
        default:
            L10n.app.couldntShowTheScreen
        }
    }
}

/// One tab: its root page and the pages pushed onto it, or, on a regular
/// width, its list beside the page the list opened.
private struct TabStack: View {
    let tab: Tab

    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window
    @Namespace private var cardZoomNamespace

    var body: some View {
        switch tabLayout(tab, window: window) {
        case .stack:
            NavigationStack(path: navigation.path(of: tab)) {
                root.navigationDestination(for: Page.self) { PageView(page: $0, zoomNamespace: cardZoomNamespace) }
            }
            .environment(\.cardZoomNamespace, cardZoomNamespace)
        case .split:
            NavigationSplitView {
                root
                    .navigationSplitViewColumnWidth(
                        min: DishSize.iPadHomeColumn,
                        ideal: DishSize.iPadHomeColumn,
                        max: DishSize.iPadSplitColumnMax
                    )
            } detail: {
                TabDetail(tab: tab)
            }
            .navigationSplitViewStyle(.balanced)
        }
    }

    @ViewBuilder private var root: some View {
        switch tab {
        case .home: HomePage()
        case .controllers: ControllersPage()
        case .connections: ConnectionsPage()
        case .settings: SettingsPage()
        }
    }
}

/// The column beside a split tab's list: the page the list opened, in a
/// stack of its own for what that page pushes. Another row's page starts
/// afresh: a PC's page asking to forget one PC does not ask for the next.
private struct TabDetail: View {
    let tab: Tab

    @Environment(ControllersStore.self) private var controllersStore
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        let opened = navigation.state.opened(in: tab)
        NavigationStack(path: navigation.detailPath(of: tab)) {
            TabDetailRoot(state: tabDetailState(
                tab,
                opened: opened,
                controllers: controllersStore.controllersFacts.controllers,
                paired: connectionsStore.pairedConnectionsWithoutLatency
            ))
            .id(opened)
            .navigationDestination(for: Page.self) { PageView(page: $0) }
        }
    }
}

/// The detail column's own page: the one opened, or before one is, the
/// invitation to pick a row of the list.
private struct TabDetailRoot: View {
    let state: TabDetailState

    var body: some View {
        switch state {
        case let .page(page):
            PageView(page: page)
        case let .pick(title, symbol):
            ContentUnavailableView(title, systemImage: symbol)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DishTheme.background)
        case .blank:
            DishTheme.background.ignoresSafeArea()
        }
    }
}

/// A pushed page. Matched `.zoom` transitions apply strictly to `PcDetailPage`
/// in `.stack` mode (`zoomNamespace != nil`); `EditBindingPage` keeps standard
/// push transitions so iOS 26 interactive zoom-dismiss never bypasses `N-14`.
private struct PageView: View {
    let page: Page
    var zoomNamespace: Namespace.ID?

    var body: some View {
        switch page {
        case .deviceName: DeviceNamePage()
        case let .controller(id): ControllerPage(id: id)
        case let .editBinding(controllerId, preselectedPcId):
            EditBindingPage(controllerId: controllerId, preselectedPcId: preselectedPcId)
        case let .pcDetail(id):
            PcDetailPage(id: id)
                .modifier(ZoomTransitionDestination(sourceId: Page.pcDetail(id: id), namespace: zoomNamespace))
        case let .gameLibrary(pcId):
            GameLibraryPage(pcId: pcId)
        case .help: HelpPage()
        case .licenses: LicensesPage()
        case .support: SupportPage()
        case .diagnostics: DiagnosticsPage()
        case let .deadZones(id): DeadZonesPage(id: id)
        case let .report(start): ReportPage(start: start)
        case let .bench(id): BenchPage(id: id)
        }
    }
}

/// Attaches `.navigationTransition(.zoom(sourceID:in:))` only when a `.stack`
/// namespace is present (gated OFF in iPad `.split` mode).
private struct ZoomTransitionDestination: ViewModifier {
    let sourceId: Page
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let namespace {
            content.navigationTransition(.zoom(sourceID: sourceId, in: namespace))
        } else {
            content
        }
    }
}

/// The accessory, attached only while there is a session to show: iOS 26.0
/// has no `isEnabled:` form, and an empty accessory still draws its glass.
private struct SessionAccessoryHost: ViewModifier {
    let hasLiveSession: Bool

    func body(content: Content) -> some View {
        if hasLiveSession {
            content.tabViewBottomAccessory {
                SessionAccessoryContent()
            }
        } else {
            content
        }
    }
}

/// Leaf observer reading volatile `sessionFacts` solely inside the accessory glass.
private struct SessionAccessoryContent: View {
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(PlaySessionStore.self) private var playStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window

    var body: some View {
        let state = sessionBarState(sessions: connectionsStore.sessionFacts.sessions, lowPower: connectionsStore.sessionFacts.lowPower)
        if let state {
            SessionBar(
                state: state,
                dim: dim,
                reconnect: connectionsStore.reconnectAllFailed,
                reconnectSession: connectionsStore.reconnectSession,
                openMouse: openMouse,
                openControlsSheet: { navigation.send(.openSheet(.sessionControls)) },
                dimHint: hintState(.dim),
                isCompactHeight: window.isCompactHeight
            )
        }
    }

    private func dim() {
        navigation.send(.dim)
    }

    private func openMouse(_ connectionId: String) {
        playStore.openMouse(for: connectionId)
        navigation.send(.openPlay(.mouse))
    }
}

/// Presents `N-14` discard confirmation for any blocked navigation leaving a dirty
/// `ControllerPage` or an in-progress Setup walk past Stage 1 (`D-86` Rule 4).
struct DirtyLeaveGuardModifier: ViewModifier {
    let host: SheetHost

    @Environment(NavigationStore.self) private var navigation
    @State private var activeEvent: NavigationEvent?
    @State private var presenting = false

    func body(content: Content) -> some View {
        let dialog = leaveGuardDialogState(for: host)
        content
            .onChange(of: navigation.pendingNavigation) { _, pending in syncPending(pending) }
            .confirmationDialog(
                dialog.title,
                isPresented: $presenting,
                titleVisibility: .visible,
                presenting: activeEvent
            ) { event in
                Button(dialog.discard, role: .destructive) { confirmDiscard(event) }
                Button(dialog.keepEditing, role: .cancel) { keepEditing() }
            } message: { _ in
                Text(dialog.message)
            }
            .onChange(of: presenting) { _, shown in syncDismissed(shown) }
            .sensoryFeedback(.warning, trigger: presenting) { _, shown in shown }
    }

    private func syncPending(_ pending: NavigationEvent?) {
        guard let pending, sheetHost(navigation.state) == host else { return }
        activeEvent = pending
        presenting = true
    }

    private func confirmDiscard(_ event: NavigationEvent) {
        activeEvent = nil
        presenting = false
        navigation.confirmDiscardAndProceed(event)
    }

    private func keepEditing() {
        activeEvent = nil
        presenting = false
        navigation.keepEditing()
    }

    private func syncDismissed(_ shown: Bool) {
        guard shouldCancelLeaveGuardOnDismiss(shown: shown, activeEvent: activeEvent) else { return }
        activeEvent = nil
        navigation.keepEditing()
    }
}

/// Only user-cancelled or backdrop dismissals (where `activeEvent` was not
/// already cleared by `confirmDiscard` / `keepEditing`) should clear `pendingNavigation`,
/// preventing a dismissed Setup guard from wiping a chained dirty `ControllerPage` guard.
func shouldCancelLeaveGuardOnDismiss(shown: Bool, activeEvent: NavigationEvent?) -> Bool {
    guard !shown else { return false }
    return activeEvent != nil
}

/// What covers the tabs. Reads `navigation.state.cover` reactively so switching
/// between `.play(.picture)` and `.play(.gamepad)` updates `PlayCover` in place
/// without tearing down the shared `.play` `fullScreenCover` or Metal surface.
private struct ShellCover: View {
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        switch navigation.state.cover {
        case .setup: SetupCover()
        case let .play(screen): PlayCover(screen: screen)
        case nil: EmptyView()
        }
    }
}

/// One presentation per kind of cover: a play screen replacing another
/// keeps the cover up and swaps what it draws.
enum CoverIdentity: Hashable {
    case setup(SetupEntry)
    case play
}

extension Cover: Identifiable {
    var id: CoverIdentity {
        switch self {
        case let .setup(entry): .setup(entry)
        case .play: .play
        }
    }
}

/// The shell as an iPad draws it: the size classes are the iPad's, and the
/// scene's own reader hands them down, with the canvas's shape.
private struct ShellPreviewOnAnIPad: View {
    var body: some View {
        ShellView()
            .modifier(WindowReader())
            .environment(\.horizontalSizeClass, .regular)
            .environment(\.verticalSizeClass, .regular)
            .dishStores(PreviewSetup.emptyContainer())
            .environment(PreviewSetup.tabsNavigation())
    }
}

#Preview("iPad on its side", traits: .landscapeLeft) {
    ShellPreviewOnAnIPad()
}

#Preview("iPad upright", traits: .portrait) {
    ShellPreviewOnAnIPad()
}
