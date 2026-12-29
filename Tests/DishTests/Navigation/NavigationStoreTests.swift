// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

/// What the store asked of the model.
@MainActor
private final class SetupLog {
    private(set) var started: [SetupEntry] = []
    private(set) var ended = 0
    func start(_ entry: SetupEntry) {
        started.append(entry)
    }

    func end() {
        ended += 1
    }
}

@MainActor
private final class PlayLog {
    private(set) var opened: [PlayScreen] = []
    private(set) var closed = 0
    func open(_ screen: PlayScreen) {
        opened.append(screen)
    }

    func close() {
        closed += 1
    }
}

@MainActor
private final class PairingLog {
    private(set) var begun: [String] = []
    private(set) var cancelled: [String] = []
    func begin(_ serverId: String) {
        begun.append(serverId)
    }

    func cancel(_ serverId: String) {
        cancelled.append(serverId)
    }
}

@MainActor
private final class ReachLog {
    private(set) var connected: [String] = []
    private(set) var learned: [Hint] = []
    func connect(_ id: String) {
        connected.append(id)
    }

    func learn(_ hint: Hint) {
        learned.append(hint)
    }
}

@MainActor
final class NavigationStoreTests: XCTestCase {

    private func store(_ onboarding: OnboardingPreferenceStore, log: SetupLog = SetupLog()) -> NavigationStore {
        NavigationStore(onboarding: onboarding, startSetup: log.start, endSetup: log.end)
    }

    private func freshDefaults() throws -> UserDefaults {
        let suite = "com.tinkernorth.dish.ios.tests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    private func completedOnboarding() throws -> OnboardingPreferenceStore {
        let onboarding = try OnboardingPreferenceStore(defaults: freshDefaults())
        onboarding.markWelcomeComplete()
        return onboarding
    }

    func testAFirstRunOpensUnderTheSetupCoverAndStartsTheWalk() throws {
        let log = SetupLog()
        let store = try store(OnboardingPreferenceStore(defaults: freshDefaults()), log: log)
        XCTAssertEqual(store.state.cover, .setup(.firstRun))
        XCTAssertEqual(store.state.tab, .home)
        XCTAssertEqual(log.started, [.firstRun])
    }

    func testACompletedWelcomeOpensOnTheTabs() throws {
        let log = SetupLog()
        XCTAssertNil(try store(completedOnboarding(), log: log).state.cover)
        XCTAssertEqual(log.started, [])
    }

    func testSkippingSetupPersistsTheWelcomeAsSeenAndEndsTheWalk() throws {
        let onboarding = try OnboardingPreferenceStore(defaults: freshDefaults())
        let log = SetupLog()
        let store = store(onboarding, log: log)
        store.send(.setupEnded(.skipped))
        XCTAssertNil(store.state.cover)
        XCTAssertTrue(onboarding.state.welcomeCompleted)
        XCTAssertEqual(log.ended, 1)
    }

    func testOpeningSetupLaterStartsTheWalkAtItsEntry() throws {
        let log = SetupLog()
        let store = try store(completedOnboarding(), log: log)
        store.send(.openSetup(.addController))
        XCTAssertEqual(store.state.cover, .setup(.addController))
        XCTAssertEqual(log.started, [.addController])
    }

    func testTheBindingsSendEvents() throws {
        let store = try store(completedOnboarding())
        store.tab.wrappedValue = .settings
        XCTAssertEqual(store.state.tab, .settings)
        store.path(of: .settings).wrappedValue = [.deviceName]
        XCTAssertEqual(store.state.path(of: .settings), [.deviceName])
        store.send(.openSetup(.guide))
        store.cover.wrappedValue = nil
        XCTAssertNil(store.state.cover, "a system dismissal is a skip")
        XCTAssertEqual(store.state.tab, .settings, "NAV-IOS-6: dismissing Setup guide returns to caller tab")
    }

    func testPlayOpensAndClosesTheModelsScreens() throws {
        let plays = PlayLog()
        let store = try NavigationStore(
            onboarding: completedOnboarding(),
            startSetup: SetupLog().start,
            endSetup: SetupLog().end,
            startPlay: plays.open,
            endPlay: plays.close
        )
        store.send(.openPlay(.gamepad))
        store.send(.openPlay(.touchpad))
        XCTAssertEqual(store.state.cover, .play(.touchpad))
        store.cover.wrappedValue = nil
        XCTAssertNil(store.state.cover, "a system dismissal closes play")
        XCTAssertEqual(plays.opened, [.gamepad, .touchpad])
        XCTAssertEqual(plays.closed, 1)
    }

    func testTheCoverBindingIgnoresARedundantNil() throws {
        let store = try store(completedOnboarding())
        store.send(.select(.settings))
        store.cover.wrappedValue = nil
        XCTAssertEqual(store.state.tab, .settings, "nothing was lowered, so nothing moved")
    }

    private func store(_ onboarding: OnboardingPreferenceStore, pairing: PairingLog) -> NavigationStore {
        NavigationStore(
            onboarding: onboarding,
            startSetup: SetupLog().start,
            endSetup: SetupLog().end,
            beginPairing: pairing.begin,
            cancelPairing: pairing.cancel
        )
    }

    func testTheSheetBindingsPresentFromTheTabsOrTheCoverAndADismissalCloses() throws {
        let pairing = PairingLog()
        let store = try store(completedOnboarding(), pairing: pairing)
        store.send(.openSheet(.pair(serverId: "den")))
        XCTAssertEqual(store.tabsSheet.wrappedValue, .pair(serverId: "den"))
        XCTAssertNil(store.setupSheet.wrappedValue)
        XCTAssertEqual(pairing.begun, ["den"])
        store.tabsSheet.wrappedValue = nil
        XCTAssertNil(store.state.sheet, "a swipe down collapses the pair sheet without killing active pairing")
        XCTAssertEqual(pairing.cancelled, [])
        store.send(.openSheet(.pair(serverId: "den")))
        store.send(.closeSheet)
        XCTAssertNil(store.state.sheet)
        XCTAssertEqual(pairing.cancelled, ["den"], "explicit Cancel on PairSheet cancels pairing")
        store.send(.openSetup(.guide))
        store.send(.openSheet(.addByAddress))
        XCTAssertEqual(store.setupSheet.wrappedValue, .addByAddress)
        XCTAssertNil(store.tabsSheet.wrappedValue)
        store.setupSheet.wrappedValue = nil
        XCTAssertNil(store.state.sheet)
    }

    func testASplitListsSelectionShowsItsPageAndClearingItClosesTheDetail() throws {
        let store = try store(completedOnboarding())
        let selection = store.listSelection(of: .controllers)
        XCTAssertNil(selection.wrappedValue)
        selection.wrappedValue = .controller(id: "a")
        selection.wrappedValue = .controller(id: "b")
        XCTAssertEqual(store.state.path(of: .controllers), [.controller(id: "b")], "a second row replaces the first")
        XCTAssertEqual(selection.wrappedValue, .controller(id: "b"))
        selection.wrappedValue = nil
        XCTAssertEqual(store.state.path(of: .controllers), [])
    }

    func testTheDetailColumnHoldsWhatIsPushedOverThePageItsListOpened() throws {
        let store = try store(completedOnboarding())
        store.send(.select(.controllers))
        store.send(.show(.controller(id: "a"), in: .controllers))
        let detail = store.detailPath(of: .controllers)
        XCTAssertEqual(detail.wrappedValue, [])
        store.send(.push(.support))
        XCTAssertEqual(detail.wrappedValue, [.support])
        detail.wrappedValue = []
        XCTAssertEqual(store.state.path(of: .controllers), [.controller(id: "a")], "a pop in the detail stops at the opened page")
    }

    func testTheSheetBindingIgnoresARedundantNil() throws {
        let pairing = PairingLog()
        let store = try store(completedOnboarding(), pairing: pairing)
        store.tabsSheet.wrappedValue = nil
        XCTAssertEqual(pairing.cancelled, [])
    }

    private func store(_ onboarding: OnboardingPreferenceStore, reach: ReachLog) -> NavigationStore {
        NavigationStore(
            onboarding: onboarding,
            startSetup: SetupLog().start,
            endSetup: SetupLog().end,
            connect: reach.connect,
            learned: reach.learn
        )
    }

    func testConnectingFromAnIntentReachesForThePCThroughTheModel() throws {
        let reach = ReachLog()
        let store = try store(completedOnboarding(), reach: reach)
        store.send(.connectTo(id: "lr"))
        XCTAssertEqual(reach.connected, ["lr"])
        XCTAssertEqual(store.state.path(of: .connections), [.pcDetail(id: "lr")])
    }

    /// TipKit hears each hint the person no longer needs, once, as it happens.
    func testTheHintsHearWhatThePersonDid() throws {
        let reach = ReachLog()
        let store = try store(completedOnboarding(), reach: reach)
        store.send(.push(.support))
        store.send(.select(.settings))
        store.send(.dim)
        store.send(.wake)
        store.send(.openSetup(.addController))
        XCTAssertEqual(reach.learned, [.supportDish, .dim, .addController])
    }

    func testShouldBlockNavigationCoversSameTabReselectSplitSwitchAndPopForDirtyEditBinding() {
        let dirtyRoute = Page.editBinding(controllerId: "a", preselectedPcId: nil)
        var state = NavigationState(tab: .controllers, paths: [.controllers: [dirtyRoute]])

        XCTAssertTrue(shouldBlockNavigation(from: state, guardedControllerId: "a", event: .select(.controllers)))
        XCTAssertFalse(shouldBlockNavigation(from: state, guardedControllerId: "a", event: .select(.home)))
        XCTAssertTrue(shouldBlockNavigation(from: state, guardedControllerId: "a", event: .show(.controller(id: "b"), in: .controllers)))
        XCTAssertFalse(
            shouldBlockNavigation(
                from: state,
                guardedControllerId: "a",
                event: .show(.editBinding(controllerId: "a", preselectedPcId: "lr"), in: .controllers)
            )
        )
        XCTAssertTrue(shouldBlockNavigation(from: state, guardedControllerId: "a", event: .pathChanged(.controllers, [])))
        XCTAssertTrue(shouldBlockNavigation(from: state, guardedControllerId: "a", event: .pop))
        XCTAssertFalse(shouldBlockNavigation(from: state, guardedControllerId: "a", event: .push(.controller(id: "a"))))
        XCTAssertFalse(shouldBlockNavigation(from: state, guardedControllerId: "a", event: .openSheet(.addByAddress)))
        XCTAssertFalse(shouldBlockNavigation(from: state, guardedControllerId: "a", event: .openPlay(.gamepad)))

        state.paths[.controllers] = [dirtyRoute, .controller(id: "a")]
        XCTAssertTrue(shouldBlockNavigation(from: state, guardedControllerId: "a", event: .select(.controllers)))
        XCTAssertTrue(shouldBlockNavigation(from: state, guardedControllerId: "a", event: .show(.controller(id: "b"), in: .controllers)))
        XCTAssertFalse(shouldBlockNavigation(from: state, guardedControllerId: "a", event: .pop))
        XCTAssertFalse(shouldBlockNavigation(from: state, guardedControllerId: nil, event: .select(.controllers)))

        let pushedFromPc = NavigationState(tab: .connections, paths: [.connections: [.pcDetail(id: "lr"), dirtyRoute]])
        XCTAssertTrue(
            shouldBlockNavigation(from: pushedFromPc, guardedControllerId: "a", event: .show(.pcDetail(id: "office"), in: .connections)),
            "dirty EditBindingPage pushed from PcDetailPage must be guarded against replacing the Connections stack"
        )
        XCTAssertTrue(shouldBlockNavigation(from: pushedFromPc, guardedControllerId: "a", event: .connectTo(id: "office")))
    }

    func testDirtyControllerDraftGuardsActiveTabReselectAndIPadSplitSwitching() throws {
        let store = try store(completedOnboarding())
        store.send(.select(.controllers))
        store.send(.show(.editBinding(controllerId: "a", preselectedPcId: nil), in: .controllers))
        store.setBindingDirty("a", isDirty: true)

        store.send(.select(.controllers))
        XCTAssertEqual(store.pendingNavigation, .select(.controllers))
        XCTAssertEqual(store.state.path(of: .controllers), [.editBinding(controllerId: "a", preselectedPcId: nil)])

        store.keepEditing()
        XCTAssertNil(store.pendingNavigation)
        XCTAssertEqual(store.dirtyControllerId, "a")

        store.send(.show(.controller(id: "b"), in: .controllers))
        XCTAssertEqual(store.pendingNavigation, .show(.controller(id: "b"), in: .controllers))
        XCTAssertEqual(store.state.path(of: .controllers), [.editBinding(controllerId: "a", preselectedPcId: nil)])

        store.confirmDiscardAndProceed()
        XCTAssertNil(store.pendingNavigation)
        XCTAssertNil(store.dirtyControllerId)
        XCTAssertEqual(store.state.path(of: .controllers), [.controller(id: "b")])

        store.send(.show(.editBinding(controllerId: "b", preselectedPcId: nil), in: .controllers))
        store.setBindingDirty("b", isDirty: true)
        store.setBindingDirty("b", isDirty: false)
        store.send(.select(.controllers))
        XCTAssertNil(store.pendingNavigation)
        XCTAssertEqual(store.state.path(of: .controllers), [])
    }

    func testSwitchingToAnotherTabDoesNotBlockAndPreservesDirtyControllerStack() throws {
        let store = try store(completedOnboarding())
        store.send(.select(.controllers))
        store.send(.show(.editBinding(controllerId: "a", preselectedPcId: nil), in: .controllers))
        store.setBindingDirty("a", isDirty: true)

        store.send(.select(.connections))
        XCTAssertNil(store.pendingNavigation)
        XCTAssertEqual(store.state.tab, .connections)
        XCTAssertEqual(store.state.path(of: .controllers), [.editBinding(controllerId: "a", preselectedPcId: nil)])
        XCTAssertEqual(store.dirtyControllerId, "a")
    }

    func testActiveTabRetapAtRootIncrementsPerTabScrollToTopTokenAndRespectsPopAndDirtyGuard() throws {
        let store = try store(completedOnboarding())
        XCTAssertEqual(store.scrollToTopToken(for: .home), 0)
        XCTAssertEqual(store.scrollToTopToken(for: .controllers), 0)

        store.send(.select(.home))
        XCTAssertEqual(store.scrollToTopToken(for: .home), 1, "re-tapping active tab at root requests scroll-to-top")
        XCTAssertEqual(store.scrollToTopToken(for: .controllers), 0)

        store.send(.select(.controllers))
        XCTAssertEqual(store.scrollToTopToken(for: .controllers), 0, "switching from another tab does not scroll-to-top")

        store.send(.show(.editBinding(controllerId: "a", preselectedPcId: nil), in: .controllers))
        store.setBindingDirty("a", isDirty: true)
        store.send(.select(.controllers))
        XCTAssertEqual(store.scrollToTopToken(for: .controllers), 0, "N-14 blocked re-tap must not scroll")

        store.setBindingDirty("a", isDirty: false)
        store.send(.select(.controllers))
        XCTAssertEqual(store.state.path(of: .controllers), [], "re-tapping with pushed stack pops to root first")
        XCTAssertEqual(store.scrollToTopToken(for: .controllers), 0, "pop-to-root does not simultaneously increment scroll token")

        store.send(.select(.controllers))
        XCTAssertEqual(store.scrollToTopToken(for: .controllers), 1, "next re-tap once at root increments scroll token")
    }
}

/// Deep-link sequence guarding (`N-14`, `D-86` Rule 4), Setup past Stage 1
/// protection, and toast haptic tone filtering.
@MainActor
final class NavigationGuardSequenceTests: XCTestCase {

    private func completedStore(log: SetupLog = SetupLog()) throws -> NavigationStore {
        let suite = "com.tinkernorth.dish.ios.tests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let onboarding = try OnboardingPreferenceStore(defaults: XCTUnwrap(UserDefaults(suiteName: suite)))
        onboarding.markWelcomeComplete()
        return NavigationStore(onboarding: onboarding, startSetup: log.start, endSetup: log.end)
    }

    func testSendSequenceHaltsOnDirtyGuardWithoutOpeningSheetOrRunningCompletion() throws {
        let store = try completedStore()
        store.send(.select(.connections))
        store.send(.show(.pcDetail(id: "lr"), in: .connections))
        store.send(.push(.editBinding(controllerId: "pad-1", preselectedPcId: "lr")))
        store.setBindingDirty("pad-1", isDirty: true)

        var scanStarted = false
        let finished = store.sendSequence(
            [.wake, .closePlay, .select(.connections), .openSheet(.addByAddress)],
            onComplete: { scanStarted = true }
        )
        XCTAssertFalse(finished)
        XCTAssertEqual(store.pendingNavigation, .select(.connections))
        XCTAssertNil(store.state.sheet, "sheet must not open over an N-14 blocked leave guard")
        XCTAssertFalse(scanStarted, "completion/scan must not run while leave guard is pending")

        store.keepEditing()
        XCTAssertNil(store.pendingNavigation)
        XCTAssertNil(store.state.sheet)
        XCTAssertFalse(scanStarted)
        XCTAssertEqual(
            store.state.path(of: .connections),
            [.pcDetail(id: "lr"), .editBinding(controllerId: "pad-1", preselectedPcId: "lr")]
        )

        XCTAssertFalse(store.sendSequence(
            [.wake, .closePlay, .select(.connections), .openSheet(.addByAddress)],
            onComplete: { scanStarted = true }
        ))
        store.confirmDiscardAndProceed()
        XCTAssertEqual(store.state.path(of: .connections), [])
        XCTAssertEqual(store.state.sheet, .addByAddress, "confirming Discard completes remaining sequence")
        XCTAssertTrue(scanStarted)
    }

    func testSetupPastStageOneDetectionAndGuardedDeferral() throws {
        var walk = SetupState(start: .welcome)
        XCTAssertFalse(isSetupWalkPastStageOne(nil))
        XCTAssertFalse(isSetupWalkPastStageOne(walk), "welcome is before Stage 1")

        walk = reduceSetup(walk, .next, localNetwork: .unknown).state
        XCTAssertEqual(walk.step, .input)
        XCTAssertFalse(isSetupWalkPastStageOne(walk), "Stage 1 Input is not past Stage 1")

        walk = reduceSetup(walk, .pickInput(.onScreen), localNetwork: .unknown).state
        XCTAssertEqual(walk.step, .localNetworkPrimer)
        XCTAssertTrue(isSetupWalkPastStageOne(walk), "Stage 2 primer is past Stage 1")

        walk = reduceSetup(walk, .localNetworkAnswered(allowed: true), localNetwork: .allowed).state
        XCTAssertEqual(walk.step, .pickPC)
        XCTAssertTrue(isSetupWalkPastStageOne(walk), "Stage 2 Pick PC is past Stage 1")

        walk = reduceSetup(walk, .pickDestination(.satellite(id: "lr")), localNetwork: .allowed).state
        XCTAssertEqual(walk.step, .review)
        XCTAssertTrue(isSetupWalkPastStageOne(walk), "Stage 3 Review is past Stage 1")

        let log = SetupLog()
        let store = try completedStore(log: log)
        store.send(.select(.controllers))
        store.send(.show(.editBinding(controllerId: "pad-1", preselectedPcId: nil), in: .controllers))
        store.setBindingDirty("pad-1", isDirty: true)
        store.send(.openSetup(.guide))

        var resumed = false
        store.deferGuardedSequence([.setupEnded(.skipped)], onComplete: { resumed = true })
        XCTAssertEqual(store.pendingNavigation, .setupEnded(.skipped))
        XCTAssertEqual(store.state.cover, .setup(.guide))
        XCTAssertFalse(resumed)

        store.confirmDiscardAndProceed()
        XCTAssertNil(store.state.cover)
        XCTAssertEqual(log.ended, 1)
        XCTAssertTrue(resumed)
        XCTAssertEqual(store.dirtyControllerId, "pad-1", "abandoning Setup preserves unrelated dirty controller guard")
    }

    func testLeaveGuardDialogStateDistinguishesTabsAndSetup() {
        let tabs = leaveGuardDialogState(for: .tabs)
        XCTAssertEqual(tabs.title, "Discard binding changes?")
        XCTAssertEqual(tabs.keepEditing, "Keep editing")
        XCTAssertEqual(tabs.discard, "Discard")

        let setup = leaveGuardDialogState(for: .setup)
        XCTAssertEqual(setup.title, "Leave setup?")
        XCTAssertEqual(setup.message, "Your setup progress won’t be saved.")
        XCTAssertEqual(setup.keepEditing, "Stay")
        XCTAssertEqual(setup.discard, "Leave")
    }

    func testChainedSetupToDirtyControllerGuardSurvivesSetupDialogDismiss() throws {
        let store = try completedStore()
        store.send(.select(.controllers))
        store.send(.show(.editBinding(controllerId: "pad-1", preselectedPcId: nil), in: .controllers))
        store.setBindingDirty("pad-1", isDirty: true)
        store.send(.openSetup(.guide))
        XCTAssertEqual(sheetHost(store.state), .setup)

        let deepLink: [NavigationEvent] = [
            .wake,
            .closePlay,
            .closeSheet,
            .select(.controllers),
            .show(.controller(id: "pad-2"), in: .controllers)
        ]
        store.deferGuardedSequence([.setupEnded(.skipped)], onComplete: { store.sendSequence(deepLink) })
        XCTAssertEqual(store.pendingNavigation, .setupEnded(.skipped))

        // Confirming Leave clears activeEvent before confirmDiscardAndProceed runs.
        let activeAfterConfirm: NavigationEvent? = nil
        store.confirmDiscardAndProceed(.setupEnded(.skipped))
        XCTAssertNil(store.state.cover)
        XCTAssertEqual(sheetHost(store.state), .tabs)
        XCTAssertEqual(store.pendingNavigation, .show(.controller(id: "pad-2"), in: .controllers))
        XCTAssertFalse(
            shouldCancelLeaveGuardOnDismiss(shown: false, activeEvent: activeAfterConfirm),
            "Setup dialog dismissal after Leave must not wipe the newly chained ControllerPage guard"
        )
        XCTAssertTrue(
            shouldCancelLeaveGuardOnDismiss(shown: false, activeEvent: .setupEnded(.skipped)),
            "backdrop dismissal while activeEvent is still set must cancel the pending guard"
        )

        store.confirmDiscardAndProceed()
        XCTAssertNil(store.pendingNavigation)
        XCTAssertEqual(store.state.path(of: .controllers), [.controller(id: "pad-2")])
    }

    func testToastSuccessTriggerFiltersNoticeToasts() {
        let success = ToastMessage(message: "Binding applied")
        let notice = ToastMessage(message: "Controller not found.", tone: .notice)
        XCTAssertEqual(toastSuccessTrigger(success), success.id)
        XCTAssertNil(toastSuccessTrigger(notice))
        XCTAssertNil(toastSuccessTrigger(nil))
    }
}
