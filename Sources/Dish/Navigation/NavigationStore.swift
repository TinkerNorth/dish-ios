// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import Observation
import SwiftUI

/// Visual/haptic tone for a transient notification toast.
enum ToastTone: Equatable {
    case success
    case notice
}

/// A transient notification toast with an optional undo action (D-71, D-91).
struct ToastMessage: Equatable, Identifiable {
    let id = UUID()
    let message: String
    let tone: ToastTone
    let actionTitle: String?
    let undoSlotId: String?
    let undoConnectionId: String?
    let undoAutoBoundSlotIds: [String]

    init(
        message: String,
        tone: ToastTone = .success,
        actionTitle: String? = nil,
        undoSlotId: String? = nil,
        undoConnectionId: String? = nil,
        undoAutoBoundSlotIds: [String] = []
    ) {
        self.message = message
        self.tone = tone
        self.actionTitle = actionTitle
        self.undoSlotId = undoSlotId
        self.undoConnectionId = undoConnectionId
        self.undoAutoBoundSlotIds = undoAutoBoundSlotIds
    }
}

/// Trigger ID for `.sensoryFeedback(.success, ...)` so only success/confirmation
/// toasts fire the crisp success haptic, never calm fallback notices.
func toastSuccessTrigger(_ toast: ToastMessage?) -> UUID? {
    guard let toast, toast.tone == .success else { return nil }
    return toast.id
}

/// The navigation machine at the app layer: it applies events, runs the
/// effects the machine returns (the welcome's completion persists; the
/// model's setup walk, play screens and pairing start and end), and hands
/// `TabView`, each `NavigationStack`, the `fullScreenCover` and the sheets
/// their bindings. On a first run it raises the setup cover before anything
/// is drawn, and starts the walk.
@MainActor
@Observable
final class NavigationStore {

    private(set) var state: NavigationState
    /// The toast currently visible over the tabs; deferred while a modal is up (D-71).
    private(set) var activeToast: ToastMessage?
    /// Slot ID of a currently dirty unified controller binding page (`N-14`).
    private(set) var dirtyControllerId: String?
    /// Blocked leave event waiting on the user's `Keep editing` / `Discard` choice (`N-14`).
    private(set) var pendingNavigation: NavigationEvent?
    /// Per-tab counters incremented when re-tapping the active tab at root (`N-5`).
    private(set) var scrollToTopTokens: [Tab: Int] = [:]

    @ObservationIgnored private var deferredToasts: [ToastMessage] = []
    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored private var pendingContinuation: [NavigationEvent] = []
    @ObservationIgnored private var pendingCompletion: (@MainActor () -> Void)?

    @ObservationIgnored private let onboarding: OnboardingPreferenceStore
    @ObservationIgnored private let startSetup: (SetupEntry) -> Void
    @ObservationIgnored private let endSetup: () -> Void
    @ObservationIgnored private let startPlay: (PlayScreen) -> Void
    @ObservationIgnored private let endPlay: () -> Void
    @ObservationIgnored private let beginPairing: (String) -> Void
    @ObservationIgnored private let cancelPairing: (String) -> Void
    @ObservationIgnored private let cancelCustomConnection: () -> Void
    @ObservationIgnored private let connect: (String) -> Void
    @ObservationIgnored private let learned: (Hint) -> Void

    /// `learned` hears which hint the person no longer needs, so TipKit
    /// puts it to rest.
    init(
        onboarding: OnboardingPreferenceStore,
        startSetup: @escaping (SetupEntry) -> Void,
        endSetup: @escaping () -> Void,
        startPlay: @escaping (PlayScreen) -> Void = { _ in },
        endPlay: @escaping () -> Void = {},
        beginPairing: @escaping (String) -> Void = { _ in },
        cancelPairing: @escaping (String) -> Void = { _ in },
        cancelCustomConnection: @escaping () -> Void = {},
        connect: @escaping (String) -> Void = { _ in },
        learned: @escaping (Hint) -> Void = { _ in }
    ) {
        self.onboarding = onboarding
        self.startSetup = startSetup
        self.endSetup = endSetup
        self.startPlay = startPlay
        self.endPlay = endPlay
        self.beginPairing = beginPairing
        self.cancelPairing = cancelPairing
        self.cancelCustomConnection = cancelCustomConnection
        self.connect = connect
        self.learned = learned
        let firstRun = !onboarding.state.welcomeCompleted
        state = NavigationState(cover: firstRun ? .setup(.firstRun) : nil)
        if firstRun {
            startSetup(.firstRun)
        }
    }

    func send(_ event: NavigationEvent) {
        if shouldBlockNavigation(from: state, guardedControllerId: dirtyControllerId, event: event) {
            pendingNavigation = event
            pendingContinuation = []
            pendingCompletion = nil
            return
        }
        applyUnblocked(event)
    }

    /// Runs a multi-event sequence (deep links, Quick Actions), halting at once
    /// if `N-14` blocks any step so later events, sheets, scans, or toasts never
    /// fire over the discard guard. Confirming Discard resumes the sequence.
    @discardableResult
    func sendSequence(_ events: [NavigationEvent], onComplete: (@MainActor () -> Void)? = nil) -> Bool {
        for index in events.indices {
            let event = events[index]
            if case let .select(tab) = event,
               state.tab == tab,
               index + 1 < events.count,
               case let .show(_, nextTab) = events[index + 1],
               nextTab == tab
            {
                continue
            }
            if shouldBlockNavigation(from: state, guardedControllerId: dirtyControllerId, event: event) {
                pendingNavigation = event
                pendingContinuation = Array(events[(index + 1)...])
                pendingCompletion = onComplete
                return false
            }
            applyUnblocked(event)
        }
        onComplete?()
        return true
    }

    /// Holds an entire sequence behind the `N-14` leave guard (for example when
    /// an external deep link arrives during an in-progress Setup walk past Stage 1).
    func deferGuardedSequence(_ events: [NavigationEvent], onComplete: (@MainActor () -> Void)? = nil) {
        guard let first = events.first else { return }
        pendingNavigation = first
        pendingContinuation = Array(events.dropFirst())
        pendingCompletion = onComplete
    }

    private func applyUnblocked(_ event: NavigationEvent) {
        let before = state
        if case let .select(tab) = event, before.tab == tab, before.path(of: tab).isEmpty {
            scrollToTopTokens[tab, default: 0] += 1
        }
        let step = reduceNavigation(before, event)
        if let guarded = dirtyControllerId,
           !step.state.paths.values.contains(where: { $0.contains { isGuardedEditBinding($0, controllerId: guarded) } })
        {
            dirtyControllerId = nil
        }
        move(to: step.state, from: before)
        step.effects.forEach(run)
        if let hint = learnedHint(event, from: before, to: step.state) {
            learned(hint)
        }
        flushDeferredToastIfClear()
    }

    func scrollToTopToken(for tab: Tab) -> Int {
        scrollToTopTokens[tab, default: 0]
    }

    func containsEditBinding(controllerId: String) -> Bool {
        state.paths.values.contains { path in
            path.contains { isGuardedEditBinding($0, controllerId: controllerId) }
        }
    }

    func setBindingDirty(_ slotId: String, isDirty: Bool) {
        if isDirty {
            dirtyControllerId = slotId
        } else if dirtyControllerId == slotId {
            dirtyControllerId = nil
            keepEditing()
        }
    }

    func setControllerDirty(_ slotId: String, isDirty: Bool) {
        setBindingDirty(slotId, isDirty: isDirty)
    }

    func keepEditing() {
        pendingNavigation = nil
        pendingContinuation = []
        pendingCompletion = nil
    }

    func confirmDiscardAndProceed(_ event: NavigationEvent? = nil) {
        let proceeding = event ?? pendingNavigation
        let remaining = pendingContinuation
        let completion = pendingCompletion
        keepEditing()
        if proceeding != .setupEnded(.skipped) {
            dirtyControllerId = nil
        }
        guard let proceeding else { return }
        sendSequence([proceeding] + remaining, onComplete: completion)
    }

    /// Posts a transient toast; deferred while any sheet or cover is up (D-71).
    func showToast(_ toast: ToastMessage) {
        if hasModalPresented {
            deferredToasts.append(toast)
            return
        }
        presentToast(toast)
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        activeToast = nil
        flushDeferredToastIfClear()
    }

    private var hasModalPresented: Bool {
        state.sheet != nil || state.cover != nil
    }

    private func flushDeferredToastIfClear() {
        guard !hasModalPresented, activeToast == nil, !deferredToasts.isEmpty else { return }
        presentToast(deferredToasts.removeFirst())
    }

    private func presentToast(_ toast: ToastMessage) {
        toastDismissTask?.cancel()
        activeToast = toast
        let id = toast.id
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, activeToast?.id == id else { return }
            dismissToast()
        }
    }

    /// A play cover rises and falls without the cover's slide, so the
    /// window's turn is the one motion; every other move animates as SwiftUI
    /// would.
    private func move(to next: NavigationState, from before: NavigationState) {
        guard playCoverMoves(from: before.cover, to: next.cover) else { return state = next }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { state = next }
    }

    private func run(_ effect: NavigationEffect) {
        switch effect {
        case .markWelcomeComplete: onboarding.markWelcomeComplete()
        case let .startSetup(entry): startSetup(entry)
        case .endSetup: endSetup()
        case let .startPlay(screen): startPlay(screen)
        case .endPlay: endPlay()
        case let .beginPairing(serverId): beginPairing(serverId)
        case let .cancelPairing(serverId): cancelPairing(serverId)
        case .cancelCustomConnection: cancelCustomConnection()
        case let .connect(id): connect(id)
        }
    }

    /// The tab bar's selection; a tap on the tab on screen is a `select` too.
    var tab: Binding<Tab> {
        Binding(get: { self.state.tab }, set: { self.send(.select($0)) })
    }

    /// A tab's stack; a pop the stack makes itself is a `pathChanged` event.
    func path(of tab: Tab) -> Binding<[Page]> {
        Binding(get: { self.state.path(of: tab) }, set: { self.send(.pathChanged(tab, $0)) })
    }

    /// A split tab's list selection: the page beside the list. A selected
    /// row is a `show`; a cleared selection closes the page.
    func listSelection(of tab: Tab) -> Binding<Page?> {
        Binding(get: { self.state.opened(in: tab) }, set: { self.listSelected($0, in: tab) })
    }

    /// A split tab's detail column: the pages pushed over the one its list
    /// opened. A pop there stops at that page.
    func detailPath(of tab: Tab) -> Binding<[Page]> {
        Binding(get: { Array(self.state.path(of: tab).dropFirst()) }, set: { self.detailMoved($0, in: tab) })
    }

    /// The cover on screen; a dismissal the system makes is `coverDismissed`.
    var cover: Binding<Cover?> {
        Binding(get: { self.state.cover }, set: { self.coverChanged($0) })
    }

    /// The sheet the tabs present while no cover is up; a swipe down closes it.
    var tabsSheet: Binding<Sheet?> {
        Binding(get: { presentedSheet(self.state, by: .tabs) }, set: { self.sheetChanged($0) })
    }

    /// The sheet the setup cover presents while it is up.
    var setupSheet: Binding<Sheet?> {
        Binding(get: { presentedSheet(self.state, by: .setup) }, set: { self.sheetChanged($0) })
    }

    private func coverChanged(_ cover: Cover?) {
        if cover == nil, state.cover != nil {
            send(.coverDismissed)
        }
    }

    private func listSelected(_ page: Page?, in tab: Tab) {
        switch page {
        case let page?: send(.show(page, in: tab))
        case nil: send(.pathChanged(tab, []))
        }
    }

    private func detailMoved(_ pages: [Page], in tab: Tab) {
        let opened = state.path(of: tab).prefix(1)
        send(.pathChanged(tab, Array(opened) + pages))
    }

    private func sheetChanged(_ sheet: Sheet?) {
        guard sheet == nil, let current = state.sheet else { return }
        if case .pair = current {
            send(.collapsePairSheet)
        } else {
            send(.closeSheet)
        }
    }
}
