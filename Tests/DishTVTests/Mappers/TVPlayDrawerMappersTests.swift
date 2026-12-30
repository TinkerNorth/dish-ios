// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import XCTest

/// The Apple TV Play surface's destination and viewers drawers
/// (`TVPlayCoverMappers`): which TVs the screen can move to, who is watching,
/// and what each viewer may do.
final class TVPlayDrawerMappersTests: XCTestCase {

    private let words = L10n.app

    // MARK: - Destination drawer

    private func destination(
        placement: ScreenVideoPlacement = .none,
        targets: [CastTargetDto] = [],
        searching: Bool = false,
        castBlocked: Bool = false
    ) -> PlayDestinationFacts {
        var response = ScreenTargetsResponse()
        response.targets = targets
        response.searching = searching
        response.castBlocked = castBlocked
        return PlayDestinationFacts(placement: placement, targets: response)
    }

    func testTheDestinationRowsNameEachTVAndMarkTheOneTheScreenIsOn() {
        let targets = [
            CastTargetDto(id: "tv-1", name: "Living Room TV"),
            CastTargetDto(id: "tv-2", name: "Cast name", nativeDish: NativeDishTargetDto(deviceId: "d2", name: "Bedroom Apple TV"))
        ]
        let casting = destination(placement: .cast(target: "tv-2", name: "Bedroom Apple TV", sentBySelf: true), targets: targets)
        let state = tvDestinationDrawerState(destination: casting, words: words)
        XCTAssertEqual(state.targets.map(\.id), ["tv-1", "tv-2"])
        XCTAssertEqual(state.targets.map(\.title), ["Living Room TV", "Bedroom Apple TV"], "a Dish on the TV names itself")
        XCTAssertEqual(state.targets.map(\.selected), [false, true])
        XCTAssertFalse(state.selfSelected)
        XCTAssertNil(state.emptyText)

        let here = tvDestinationDrawerState(destination: destination(placement: .selfDevice, targets: targets), words: words)
        XCTAssertTrue(here.selfSelected)
        XCTAssertEqual(here.targets.map(\.selected), [false, false])
        let elsewhere = tvDestinationDrawerState(destination: destination(placement: .otherDevice, targets: targets), words: words)
        XCTAssertFalse(elsewhere.selfSelected)
        XCTAssertEqual(elsewhere.targets.map(\.selected), [false, false])
    }

    func testAnEmptyDestinationListSaysWhetherItIsStillLooking() {
        XCTAssertEqual(tvDestinationDrawerState(destination: destination(searching: true), words: words).emptyText, words.lookingForTVs)
        XCTAssertEqual(tvDestinationDrawerState(destination: destination(), words: words).emptyText, words.noTVsFound)
        XCTAssertFalse(tvDestinationDrawerState(destination: destination(), words: words).showCastFirewallHint)
        XCTAssertTrue(tvDestinationDrawerState(destination: destination(castBlocked: true), words: words).showCastFirewallHint)
    }

    // MARK: - Viewers drawer

    func testTheRosterNamesDisplaysAndViewersAndFallsBackForTheUnnamed() {
        let facts = MultiStreamFacts(
            enabled: true,
            displays: [HostDisplayDto(id: "d1", name: "Main"), HostDisplayDto(id: "d2", name: "")],
            roster: [
                StreamRosterEntryDto(
                    streamId: "1",
                    deviceId: "tv",
                    deviceName: "Apple TV",
                    displayId: "d2",
                    inputPolicy: .interactive,
                    isSelf: true
                ),
                StreamRosterEntryDto(streamId: "2", deviceId: "guest-ipad", deviceName: "", displayId: "d1", inputPolicy: .gamepadOnly)
            ]
        )
        let state = tvRosterDrawerState(facts: facts, words: words)
        XCTAssertEqual(state.displays.map(\.title), ["Main", words.virtualDisplay])
        XCTAssertEqual(state.displays.map(\.selected), [false, true], "the display this Apple TV watches is the selected one")
        XCTAssertEqual(state.entries.map(\.id), ["1", "2"])
        XCTAssertEqual(state.entries.map(\.title), ["Apple TV", "guest-ipad"])
        XCTAssertEqual(state.entries.map(\.policyText), [words.inputPolicyInteractive, words.inputPolicyGamepadOnly])
        XCTAssertEqual(state.entries.map(\.policy), [.interactive, .gamepadOnly])
        XCTAssertEqual(state.entries.map(\.showAdminControls), [false, false], "a guest has no controls over anyone")
        XCTAssertFalse(state.isAdmin)
        XCTAssertFalse(state.panicMuted)
        XCTAssertEqual(state.panicButtonTitle, words.panicMuteGuestsAction)
    }

    func testAnAdminHasControlsOverEveryoneButItselfAndTheMuteButtonTurnsAround() {
        let facts = MultiStreamFacts(
            enabled: true,
            isAdmin: true,
            panicMuted: true,
            roster: [
                StreamRosterEntryDto(streamId: "1", deviceId: "tv", isSelf: true),
                StreamRosterEntryDto(streamId: "2", deviceId: "guest")
            ]
        )
        let state = tvRosterDrawerState(facts: facts, words: words)
        XCTAssertEqual(state.entries.map(\.showAdminControls), [false, true])
        XCTAssertTrue(state.isAdmin)
        XCTAssertTrue(state.panicMuted)
        XCTAssertEqual(state.panicButtonTitle, words.unmuteGuestsAction)
        XCTAssertEqual(state.displays.map(\.id), [])
    }

    func testAPolicyIsNamedAndAPendingViewerIsNamedForItsApprovalFirst() {
        XCTAssertEqual(tvStreamPolicyLabel(.interactive, pending: false, words: words), words.inputPolicyInteractive)
        XCTAssertEqual(tvStreamPolicyLabel(.gamepadOnly, pending: false, words: words), words.inputPolicyGamepadOnly)
        XCTAssertEqual(tvStreamPolicyLabel(.viewOnly, pending: false, words: words), words.inputPolicyViewOnly)
        for policy in StreamInputPolicyDto.allCases {
            XCTAssertEqual(tvStreamPolicyLabel(policy, pending: true, words: words), words.inputPolicyPendingApproval)
        }
    }
}
