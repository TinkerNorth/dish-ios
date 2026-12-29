// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import XCTest
@testable import Dish

/// Every event against every state the machine can be in
/// (docs/UI_CONTRACT.md, "The shell").
final class NavigationMachineTests: XCTestCase {

    func testTheAppOpensOnHomeWithFourEmptyStacksAndNoCover() {
        let state = NavigationState()
        XCTAssertEqual(state.tab, .home)
        XCTAssertEqual(Tab.allCases.map(state.path(of:)), [[], [], [], []])
        XCTAssertNil(state.cover)
    }

    func testSelectingATabSwitchesAndKeepsEveryTabsStack() {
        let step = after(.select(.settings), .push(.deviceName), .select(.connections))
        XCTAssertEqual(step.state.tab, .connections)
        XCTAssertEqual(step.state.path(of: .settings), [.deviceName], "the stack waits for the tab to come back")
        XCTAssertEqual(step.state.path(of: .connections), [])
        XCTAssertEqual(step.effects, [])
    }

    func testSelectingTheTabOnScreenPopsItToItsRoot() {
        let step = after(.select(.settings), .push(.deviceName), .select(.settings))
        XCTAssertEqual(step.state.tab, .settings)
        XCTAssertEqual(step.state.path(of: .settings), [])
    }

    func testSupportDishOpensFromSettings() {
        let fromSettings = after(.select(.settings), .push(.support))
        XCTAssertEqual(fromSettings.state.path(of: .settings), [.support])
        XCTAssertEqual(fromSettings.state.path(of: .controllers), [])
    }

    func testHelpAndTheLicensesPushOntoSettings() {
        let step = after(.select(.settings), .push(.help), .select(.settings), .push(.licenses))
        XCTAssertEqual(step.state.path(of: .settings), [.licenses], "a tap on Settings unwinds Help first")
    }

    func testDiagnosticsPushesOntoSettings() {
        let step = after(.select(.settings), .push(.diagnostics))
        XCTAssertEqual(step.state.path(of: .settings), [.diagnostics])
        XCTAssertEqual(step.effects, [], "a page starts nothing in the model; its appearance does")
    }

    func testAPushLandsOnTheTabOnScreen() {
        let step = after(.select(.settings), .push(.deviceName))
        XCTAssertEqual(step.state.path(of: .settings), [.deviceName])
        XCTAssertEqual(step.state.path(of: .controllers), [])
    }

    func testTheStacksOwnMoveIsRecorded() {
        let step = after(.select(.settings), .push(.deviceName), .pathChanged(.settings, []))
        XCTAssertEqual(step.state.path(of: .settings), [])
        XCTAssertEqual(step.state.tab, .settings)
    }

    func testOpeningSetupRaisesTheCoverAtItsEntryAndStartsTheWalk() {
        for entry in [SetupEntry.firstRun, .addController, .guide] {
            let step = after(.openSetup(entry))
            XCTAssertEqual(step.state.cover, .setup(entry))
            XCTAssertEqual(step.effects, [.startSetup(entry)])
        }
        XCTAssertEqual(after(.dim, .openSetup(.guide)).state.cover, .setup(.guide), "setup rises under the dim")
    }

    func testSkippingSetupPreservesCallerTabForGuideAndLandsOnHomeForFirstRun() {
        let fromGuide = after(.select(.settings), .openSetup(.guide), .setupEnded(.skipped))
        XCTAssertNil(fromGuide.state.cover)
        XCTAssertEqual(fromGuide.state.tab, .settings, "NAV-IOS-6: Setup guide returns to caller tab")
        XCTAssertEqual(fromGuide.effects, [.startSetup(.guide), .endSetup, .markWelcomeComplete])

        let fromFirstRun = after(.select(.settings), .openSetup(.firstRun), .setupEnded(.skipped))
        XCTAssertNil(fromFirstRun.state.cover)
        XCTAssertEqual(fromFirstRun.state.tab, .home, "First-run onboarding lands on Home")
    }

    func testBindingLandsOnHomeAndCompletesTheWelcome() {
        let step = after(.openSetup(.firstRun), .setupEnded(.bound))
        XCTAssertNil(step.state.cover)
        XCTAssertEqual(step.state.tab, .home)
        XCTAssertEqual(step.effects, [.startSetup(.firstRun), .endSetup, .markWelcomeComplete])
    }

    func testASetupEndingWithNoSetupUpChangesNothing() {
        let before = after(.select(.connections)).state
        let step = reduceNavigation(before, .setupEnded(.skipped))
        XCTAssertEqual(step.state, before)
        XCTAssertEqual(step.effects, [])
        let dimmed = after(.dim).state
        XCTAssertEqual(reduceNavigation(dimmed, .setupEnded(.bound)).state, dimmed, "the dim is not setup")
    }

    /// The dim lies over whatever is on screen and moves nothing under it:
    /// the tabs, a sheet, the setup walk and a play screen all stay.
    func testTheDimLiesOverWhateverIsOnScreen() {
        let overTabs = after(.dim)
        XCTAssertEqual(overTabs.state, NavigationState(dimmed: true))
        XCTAssertEqual(overTabs.effects, [])
        let overSheet = after(.openSheet(.addByAddress), .dim).state
        XCTAssertTrue(overSheet.dimmed)
        XCTAssertEqual(overSheet.sheet, .addByAddress, "the sheet stays, its pairing with it")
        let overSetup = after(.openSetup(.firstRun), .dim).state
        XCTAssertTrue(overSetup.dimmed)
        XCTAssertEqual(overSetup.cover, .setup(.firstRun), "setup stays")
        XCTAssertEqual(after(.dim, .dim).state, overTabs.state, "dimmed already")
    }

    func testWakingLiftsTheDimAndNothingElse() {
        let woken = after(.dim, .wake)
        XCTAssertFalse(woken.state.dimmed)
        XCTAssertNil(woken.state.cover)
        XCTAssertEqual(woken.effects, [])
        let underSetup = after(.openSetup(.guide), .dim, .wake).state
        XCTAssertFalse(underSetup.dimmed)
        XCTAssertEqual(underSetup.cover, .setup(.guide))
        XCTAssertEqual(after(.wake).state, NavigationState(), "nothing to lift")
    }

    func testADismissedCoverEndsWhatItShowed() {
        let skipped = after(.openSetup(.firstRun), .coverDismissed)
        XCTAssertNil(skipped.state.cover)
        XCTAssertEqual(skipped.state.tab, .home)
        XCTAssertEqual(skipped.effects, [.startSetup(.firstRun), .endSetup, .markWelcomeComplete])
        XCTAssertEqual(after(.dim, .coverDismissed).state, after(.dim).state, "the dim is no cover to lower")
        XCTAssertEqual(after(.coverDismissed).state, NavigationState(), "nothing to lower")
    }

    func testOpeningAPlayScreenRaisesItsCoverAndStartsIt() {
        for screen in PlayScreen.allCases {
            let step = after(.select(.settings), .openPlay(screen))
            XCTAssertEqual(step.state.cover, .play(screen))
            XCTAssertEqual(step.state.tab, .settings, "the tabs wait under the cover")
            XCTAssertEqual(step.effects, [.startPlay(screen)])
        }
    }

    func testClosingPlayLowersItsCoverAndEndsIt() {
        let step = after(.openPlay(.gamepad), .closePlay)
        XCTAssertNil(step.state.cover)
        XCTAssertEqual(step.effects, [.startPlay(.gamepad), .endPlay])
    }

    func testClosingPlayWithNoPlayUpChangesNothing() {
        XCTAssertEqual(after(.closePlay).state, NavigationState())
        XCTAssertEqual(after(.closePlay).effects, [])
        let step = after(.openSetup(.guide), .closePlay)
        XCTAssertEqual(step.state.cover, .setup(.guide), "setup is not play")
        XCTAssertEqual(step.effects, [.startSetup(.guide)])
    }

    func testAPlayScreenReplacingAnotherKeepsTheOneCover() {
        let step = after(.openPlay(.gamepad), .openPlay(.mouse))
        XCTAssertEqual(step.state.cover, .play(.mouse))
        XCTAssertEqual(step.effects, [.startPlay(.gamepad), .startPlay(.mouse)], "a screen replacing a screen ends nothing")
        XCTAssertEqual(Cover.play(.gamepad).id, Cover.play(.mouse).id, "the same presentation stays up")
    }

    func testACoverReplacingAnotherEndsWhatItReplaced() {
        let setupOverPlay = after(.openPlay(.gamepad), .openSetup(.addController))
        XCTAssertEqual(setupOverPlay.state.cover, .setup(.addController))
        XCTAssertEqual(setupOverPlay.effects, [.startPlay(.gamepad), .endPlay, .startSetup(.addController)])
        let playOverSetup = after(.openSetup(.firstRun), .openPlay(.touchpad))
        XCTAssertEqual(playOverSetup.state.cover, .play(.touchpad))
        XCTAssertEqual(playOverSetup.effects, [.startSetup(.firstRun), .endSetup, .startPlay(.touchpad)])
        let playUnderDim = after(.dim, .openPlay(.gamepad))
        XCTAssertEqual(playUnderDim.state.cover, .play(.gamepad))
        XCTAssertTrue(playUnderDim.state.dimmed, "a cover rising under the dim waits for a touch")
        XCTAssertEqual(playUnderDim.effects, [.startPlay(.gamepad)])
    }

    /// The gamepad left alone dims like any screen, and the dim ends no play:
    /// what the screen holds goes on underneath until a touch wakes it.
    func testTheDimLiesOverPlayAndEndsNothing() {
        let step = after(.openPlay(.gamepad), .dim)
        XCTAssertEqual(step.state.cover, .play(.gamepad))
        XCTAssertTrue(step.state.dimmed)
        XCTAssertEqual(step.effects, [.startPlay(.gamepad)])
        XCTAssertEqual(after(.openPlay(.gamepad), .dim, .wake).state.cover, .play(.gamepad), "waking lands back on the gamepad")
    }

    func testADismissedPlayCoverClosesPlay() {
        let step = after(.openPlay(.mouse), .coverDismissed)
        XCTAssertNil(step.state.cover)
        XCTAssertEqual(step.effects, [.startPlay(.mouse), .endPlay])
    }

    func testAControllerRowPushesItsPageOntoControllers() {
        let step = after(.select(.controllers), .push(.controller(id: "pad")))
        XCTAssertEqual(step.state.path(of: .controllers), [.controller(id: "pad")])
    }

    func testAPairedRowPushesItsPCsPageAndForgetPopsIt() {
        let pushed = after(.select(.connections), .push(.pcDetail(id: "den")))
        XCTAssertEqual(pushed.state.path(of: .connections), [.pcDetail(id: "den")])
        let popped = after(.select(.connections), .push(.pcDetail(id: "den")), .pop)
        XCTAssertEqual(popped.state.path(of: .connections), [])
        XCTAssertEqual(popped.effects, [])
        XCTAssertEqual(after(.pop).state, NavigationState(), "nothing to pop")
    }

    // MARK: - A list's pages, on a phone's stack and beside an iPad's list

    func testAListShowsItsPageAloneSoASecondRowReplacesTheFirst() {
        let step = after(.show(.controller(id: "a"), in: .controllers), .show(.controller(id: "b"), in: .controllers))
        XCTAssertEqual(step.state.path(of: .controllers), [.controller(id: "b")], "beside the list, one page at a time")
        XCTAssertEqual(step.effects, [])
    }

    func testShowingFromAPhonesListIsThePushFromItsRoot() {
        let shown = after(.select(.connections), .show(.pcDetail(id: "den"), in: .connections))
        let pushed = after(.select(.connections), .push(.pcDetail(id: "den")))
        XCTAssertEqual(shown.state, pushed.state)
    }

    func testShowingDropsWhatWasPushedOverThePageItReplaces() {
        let step = after(.show(.controller(id: "a"), in: .controllers), .push(.support), .show(.controller(id: "b"), in: .controllers))
        XCTAssertEqual(step.state.path(of: .controllers), [.controller(id: "b")])
    }

    func testShowingNamesItsOwnTabAndLeavesTheOthers() {
        let step = after(.select(.settings), .push(.help), .show(.pcDetail(id: "den"), in: .connections))
        XCTAssertEqual(step.state.path(of: .connections), [.pcDetail(id: "den")])
        XCTAssertEqual(step.state.path(of: .settings), [.help])
        XCTAssertEqual(step.state.tab, .settings, "the list on screen is the tab on screen; showing selects nothing")
    }

    func testTheOpenedPageIsTheFirstOfItsTabsStack() {
        let state = after(.show(.controller(id: "a"), in: .controllers), .push(.support)).state
        XCTAssertEqual(state.opened(in: .controllers), .controller(id: "a"))
        XCTAssertNil(state.opened(in: .connections))
    }

    // MARK: - Sheets

    func testPairOpensTheSheetAndBeginsThePairing() {
        let step = after(.select(.connections), .openSheet(.pair(serverId: "den")))
        XCTAssertEqual(step.state.sheet, .pair(serverId: "den"))
        XCTAssertEqual(step.effects, [.beginPairing(serverId: "den")])
        XCTAssertEqual(step.state.tab, .connections, "the tabs wait under the sheet")
    }

    func testAddByAddressOpensItsSheetWithNothingToBegin() {
        let step = after(.openSheet(.addByAddress))
        XCTAssertEqual(step.state.sheet, .addByAddress)
        XCTAssertEqual(step.effects, [])
    }

    /// The Lightning note's sheet, from the Controllers tab or from setup's
    /// Input step: nothing begins with it, nothing is cancelled with it, and
    /// the model's card closing leaves it be.
    func testTheAdapterSheetOpensAndClosesWithNothingToBeginOrCancel() {
        let opened = after(.openSheet(.lightningAdapter))
        XCTAssertEqual(opened.state.sheet, .lightningAdapter)
        XCTAssertEqual(opened.effects, [])
        XCTAssertEqual(after(.openSheet(.lightningAdapter), .closeSheet).effects, [])
        let overSetup = after(.openSetup(.addController), .openSheet(.lightningAdapter))
        XCTAssertEqual(overSetup.state.sheet, .lightningAdapter)
        XCTAssertEqual(overSetup.effects, [.startSetup(.addController)])
        XCTAssertEqual(after(.openSheet(.lightningAdapter), .pairingChanged(serverId: nil)).state.sheet, .lightningAdapter)
    }

    /// A pairing that arrives while the screen is dimmed still opens its
    /// sheet, under the dim, for the touch that wakes to find.
    func testASheetOpensOverTheSetupCoverAndUnderTheDimButNotOverPlay() {
        let overSetup = after(.openSetup(.firstRun), .openSheet(.pair(serverId: "den")))
        XCTAssertEqual(overSetup.state.sheet, .pair(serverId: "den"))
        XCTAssertEqual(overSetup.state.cover, .setup(.firstRun))
        XCTAssertEqual(overSetup.effects, [.startSetup(.firstRun), .beginPairing(serverId: "den")])
        XCTAssertNil(after(.openPlay(.gamepad), .openSheet(.addByAddress)).state.sheet)
        let underDim = after(.dim, .openSheet(.pair(serverId: "den")))
        XCTAssertEqual(underDim.state.sheet, .pair(serverId: "den"))
        XCTAssertTrue(underDim.state.dimmed, "the dim stays until a touch")
    }

    func testClosingThePairSheetCancelsThePairing() {
        let step = after(.openSheet(.pair(serverId: "den")), .closeSheet)
        XCTAssertNil(step.state.sheet)
        XCTAssertEqual(step.effects, [.beginPairing(serverId: "den"), .cancelPairing(serverId: "den")])
        let collapsed = after(.openSheet(.pair(serverId: "den")), .collapsePairSheet)
        XCTAssertNil(collapsed.state.sheet)
        XCTAssertEqual(collapsed.effects, [.beginPairing(serverId: "den")], "interactive dismissal keeps pairing active")
        XCTAssertEqual(
            after(.openSheet(.addByAddress), .closeSheet).effects,
            [.cancelCustomConnection],
            "closing or swiping down Custom connection cancels any in-flight probe"
        )
        XCTAssertEqual(after(.closeSheet).state, NavigationState(), "nothing to close")
    }

    func testTheModelsCardOpeningRaisesThePairSheetWithoutBeginningAgain() {
        let step = after(.openSheet(.addByAddress), .pairingChanged(serverId: "den"))
        XCTAssertEqual(step.state.sheet, .pair(serverId: "den"), "the card replaces the address sheet")
        XCTAssertEqual(step.effects, [], "the model already pairs")
        let same = after(.openSheet(.pair(serverId: "den")), .pairingChanged(serverId: "den"))
        XCTAssertEqual(same.state.sheet, .pair(serverId: "den"))
        XCTAssertEqual(same.effects, [.beginPairing(serverId: "den")])
    }

    func testTheModelsCardClosingLowersThePairSheetAndNothingElse() {
        let step = after(.openSheet(.pair(serverId: "den")), .pairingChanged(serverId: nil))
        XCTAssertNil(step.state.sheet)
        XCTAssertEqual(step.effects, [.beginPairing(serverId: "den")], "paired or cancelled in the model: nothing left to cancel")
        XCTAssertEqual(after(.openSheet(.addByAddress), .pairingChanged(serverId: nil)).state.sheet, .addByAddress)
    }

    func testACoverRisingOrFallingDropsTheSheet() {
        let setupEnded = after(.openSetup(.firstRun), .openSheet(.pair(serverId: "den")), .setupEnded(.skipped))
        XCTAssertNil(setupEnded.state.sheet)
        XCTAssertEqual(
            setupEnded.effects,
            [.startSetup(.firstRun), .beginPairing(serverId: "den"), .cancelPairing(serverId: "den"), .endSetup, .markWelcomeComplete]
        )
        let playOverSheet = after(.openSheet(.addByAddress), .openPlay(.gamepad))
        XCTAssertNil(playOverSheet.state.sheet)
        XCTAssertEqual(playOverSheet.effects, [.cancelCustomConnection, .startPlay(.gamepad)])
    }

    // MARK: - App Intents

    /// Siri, Spotlight or Shortcuts' Connect to a PC: the PC's page alone
    /// on Connections, while the model reaches for it.
    func testConnectingFromAnIntentShowsThePCsPageAloneOnConnectionsAndReachesForIt() {
        let step = after(.select(.settings), .push(.deviceName), .select(.connections), .push(.pcDetail(id: "den")), .connectTo(id: "lr"))
        XCTAssertEqual(step.state.tab, .connections)
        XCTAssertEqual(step.state.path(of: .connections), [.pcDetail(id: "lr")])
        XCTAssertEqual(step.state.path(of: .settings), [.deviceName], "the other stacks wait")
        XCTAssertEqual(step.effects, [.connect(id: "lr")])
    }

    func testConnectingFromAnIntentWakesTheDimAndTakesASheetWithIt() {
        let overDim = after(.dim, .connectTo(id: "lr"))
        XCTAssertNil(overDim.state.cover)
        XCTAssertEqual(overDim.state.path(of: .connections), [.pcDetail(id: "lr")])
        XCTAssertEqual(overDim.effects, [.connect(id: "lr")])
        let overSheet = after(.openSheet(.pair(serverId: "den")), .connectTo(id: "lr"))
        XCTAssertNil(overSheet.state.sheet)
        XCTAssertEqual(overSheet.effects, [.beginPairing(serverId: "den"), .cancelPairing(serverId: "den"), .connect(id: "lr")])
        let samePcSheet = after(.openSheet(.pair(serverId: "den")), .connectTo(id: "den"))
        XCTAssertEqual(samePcSheet.state.sheet, .pair(serverId: "den"), "navigating to the same PC keeps its pairing sheet open")
        XCTAssertEqual(samePcSheet.effects, [.beginPairing(serverId: "den"), .connect(id: "den")])
    }

    /// Under play or the setup walk the screen stays as it is; the PC is
    /// still reached for.
    func testConnectingFromAnIntentUnderPlayOrSetupOnlyReachesForThePC() {
        let underPlay = after(.openPlay(.gamepad), .connectTo(id: "lr"))
        XCTAssertEqual(underPlay.state.cover, .play(.gamepad))
        XCTAssertEqual(underPlay.state.path(of: .connections), [])
        XCTAssertEqual(underPlay.effects, [.startPlay(.gamepad), .connect(id: "lr")])
        let underSetup = after(.openSetup(.firstRun), .openSheet(.addByAddress), .connectTo(id: "lr"))
        XCTAssertEqual(underSetup.state.cover, .setup(.firstRun))
        XCTAssertEqual(underSetup.state.sheet, .addByAddress, "the walk's sheet stays")
        XCTAssertEqual(underSetup.state.tab, .home)
        XCTAssertEqual(underSetup.effects, [.startSetup(.firstRun), .connect(id: "lr")])
    }

    func testTheSheetIsPresentedByTheTabsOrTheSetupCover() {
        let tabs = after(.openSheet(.addByAddress)).state
        XCTAssertEqual(presentedSheet(tabs, by: .tabs), .addByAddress)
        XCTAssertNil(presentedSheet(tabs, by: .setup))
        let setup = after(.openSetup(.guide), .openSheet(.pair(serverId: "den"))).state
        XCTAssertEqual(presentedSheet(setup, by: .setup), .pair(serverId: "den"))
        XCTAssertNil(presentedSheet(setup, by: .tabs))
    }
}

private extension NavigationMachineTests {
    func after(_ events: NavigationEvent..., from start: NavigationState = NavigationState()) -> NavigationStep {
        events.reduce(NavigationStep(state: start, effects: [])) { step, event in
            let next = reduceNavigation(step.state, event)
            return NavigationStep(state: next.state, effects: step.effects + next.effects)
        }
    }
}

final class NavigationCustomConnectionTests: XCTestCase {

    func testAddByAddressCompletedDismissesOnlyAddByAddressSheet() {
        let dismissed = reduceNavigation(reduceNavigation(NavigationState(), .openSheet(.addByAddress)).state, .addByAddressCompleted)
        XCTAssertNil(dismissed.state.sheet)
        XCTAssertEqual(dismissed.effects, [])

        let pairingState = reduceNavigation(NavigationState(), .openSheet(.pair(serverId: "den"))).state
        let keepsPair = reduceNavigation(pairingState, .addByAddressCompleted)
        XCTAssertEqual(keepsPair.state.sheet, .pair(serverId: "den"))
    }
}
