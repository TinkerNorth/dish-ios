// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI
import XCTest
@testable import Dish

/// The tab bar, the session accessory and what the scene does with the
/// screen, from the engine's facts.
final class ShellMappersTests: XCTestCase {

    func testTheTabsAreHomeControllersConnectionsAndSettingsWithTheirSymbols() {
        let items = tabItems(facts: FactsFixture.shell())
        XCTAssertEqual(items.map(\.tab), [.home, .controllers, .connections, .settings])
        XCTAssertEqual(items.map(\.title), ["Home", "Controllers", "Connections", "Settings"])
        XCTAssertEqual(items.map(\.symbol), ["house", "gamecontroller", "antenna.radiowaves.left.and.right", "gearshape"])
        XCTAssertEqual(items.map(\.badge), [nil, nil, nil, nil])
    }

    func testConnectionsWearsABadgeWhileTheSessionsPCStoppedResponding() {
        let items = tabItems(facts: FactsFixture.shell(session: FactsFixture.stopped))
        XCTAssertEqual(items.map(\.badge), [nil, nil, 1, nil])
        XCTAssertEqual(items.map(\.badgeCount), [0, 0, 1, 0])
    }

    func testTheBadgeIsOnlyForAPCThatStoppedResponding() {
        XCTAssertNil(connectionsBadge(session: nil))
        XCTAssertNil(connectionsBadge(session: FactsFixture.streaming()))
        XCTAssertNil(connectionsBadge(session: FactsFixture.reconnecting), "a PC coming back needs nothing yet")
        XCTAssertEqual(connectionsBadge(session: FactsFixture.stopped), 1)
    }

    /// The badge also counts each paired PC that needs the person: a key
    /// the PC revoked, or an attempt that failed.
    func testTheBadgeCountsThePairedPCsThatNeedThePerson() {
        let revoked = ConnectionFact(id: "den", name: "Den PC", address: "192.168.1.41", kind: .satellite, state: .needsPairing)
        let failed = ConnectionFact(
            id: "office",
            name: "Office PC",
            address: "192.168.1.40",
            kind: .satellite,
            state: .offline(lastSeen: nil),
            notice: .unreachable(detail: "")
        )
        let fine = ConnectionFact(
            id: "lr",
            name: "Living Room PC",
            address: "192.168.1.24",
            kind: .satellite,
            state: .online(latencyMs: 4, controllers: 1)
        )
        XCTAssertEqual(connectionsBadge(session: nil, paired: [revoked, failed, fine]), 2)
        XCTAssertEqual(connectionsBadge(session: FactsFixture.stopped, paired: [revoked]), 2)
        XCTAssertNil(connectionsBadge(session: nil, paired: [fine]))
        XCTAssertTrue(needsAttention(revoked))
        XCTAssertTrue(needsAttention(failed))
        XCTAssertFalse(needsAttention(fine))
    }

    func testThereIsNoSessionBarWhileNothingStreams() {
        XCTAssertNil(sessionBarState(nil))
    }

    func testAStreamingSessionNamesItsPCPadsAndLatency() {
        XCTAssertEqual(
            sessionBarState(FactsFixture.streaming()),
            .streaming(
                pcName: "Living Room PC",
                line: "Streaming · 3 pads · 4 ms",
                shortLine: "3 pads · 4 ms",
                dim: "Dim",
                openMouse: nil,
                connectionId: ""
            )
        )
    }

    func testASessionWithNoLatencyYetLeavesItOut() {
        XCTAssertEqual(
            sessionBarState(FactsFixture.streaming(pads: 2, latencyMs: nil)),
            .streaming(
                pcName: "Living Room PC",
                line: "Streaming · 2 pads",
                shortLine: "2 pads",
                dim: "Dim",
                openMouse: nil,
                connectionId: ""
            )
        )
    }

    /// The last seconds of the low-power countdown take the streaming line,
    /// on the full bar and the minimized one alike.
    func testTheLowPowerCountdownTakesTheStreamingLine() {
        let counting = LowPowerFact(countdown: 3, due: false)
        XCTAssertEqual(
            sessionBarState(FactsFixture.streaming(), lowPower: counting),
            .streaming(
                pcName: "Living Room PC",
                line: "Low power in 3 s",
                shortLine: "Low power in 3 s",
                dim: "Dim",
                openMouse: nil,
                connectionId: ""
            )
        )
        XCTAssertEqual(
            sessionBarState(FactsFixture.stopped, lowPower: counting),
            sessionBarState(FactsFixture.stopped),
            "a problem speaks first"
        )
    }

    /// While the PC the person reached for comes back, the accessory shows
    /// it with the spinner's line and no button.
    func testAPCBeingBroughtBackShowsAsReconnecting() {
        XCTAssertEqual(sessionBarState(FactsFixture.reconnecting), .reconnecting(pcName: "Living Room PC", line: "Connecting…"))
        let counting = LowPowerFact(countdown: 3, due: false)
        XCTAssertEqual(sessionBarState(FactsFixture.reconnecting, lowPower: counting), sessionBarState(FactsFixture.reconnecting))
    }

    /// A bound PC's failure takes the accessory's problem shape, worded for
    /// the PC, with Reconnect.
    func testABoundPCsFailureIsWordedOnTheAccessoryWithReconnect() {
        let failed = SessionFact(id: "lr", pcName: "Living Room PC", pads: 2, latencyMs: nil, phase: .failed(.dataPathBlocked))
        XCTAssertEqual(
            sessionBarState(failed),
            .problem(
                pcName: "Living Room PC",
                line: "No data gets through to Living Room PC. The network may block traffic between devices, or the PC’s firewall does.",
                reconnect: "Reconnect",
                connectionId: "lr"
            )
        )
        let taken = SessionFact(id: "lr", pcName: "Living Room PC", pads: 1, latencyMs: nil, phase: .failed(.sessionReplaced))
        XCTAssertEqual(
            sessionBarState(taken),
            .problem(
                pcName: "Living Room PC",
                line: "Another device took over Living Room PC. Connect to take it back.",
                reconnect: "Reconnect",
                connectionId: "lr"
            )
        )
    }

    func testCompactControlsKeepTheOnlyEligibleMouseAndAddressRecovery() throws {
        let pointer = SessionFact(id: "a", pcName: "Office", pads: 0, latencyMs: 4, phase: .streaming, canOpenMouse: true)
        let single = try SessionQuickControls(XCTUnwrap(sessionBarState(pointer)))
        XCTAssertEqual(single.mouse?.id, "a")
        XCTAssertNotNil(single.dimTitle)
        XCTAssertTrue(single.summary.contains("Office"))
        let mixed = try SessionQuickControls(XCTUnwrap(sessionBarState(sessions: [pointer, FactsFixture.stopped])))
        XCTAssertNil(mixed.mouse)
        XCTAssertNotNil(mixed.reconnectTitle)
        XCTAssertNil(mixed.reconnectId)
        let trouble = try SessionQuickControls(XCTUnwrap(sessionBarState(FactsFixture.stopped)))
        XCTAssertEqual(trouble.reconnectId, FactsFixture.stopped.id)
        XCTAssertNil(trouble.mouse)
        let recovering = try SessionQuickControls(XCTUnwrap(sessionBarState(FactsFixture.reconnecting)))
        XCTAssertNil(recovering.reconnectTitle)
        XCTAssertNil(recovering.mouse)
    }

    func testMultiPcSessionBarSummarizesAndGroupsReconnect() {
        let streaming = SessionFact(id: "a", pcName: "Living Room", pads: 1, latencyMs: 4, phase: .streaming, canOpenMouse: true)
        let stopped1 = SessionFact(id: "b", pcName: "Office", pads: 1, latencyMs: nil, phase: .stoppedResponding)
        let stopped2 = SessionFact(id: "c", pcName: "Den", pads: 1, latencyMs: nil, phase: .failed(.unreachable(detail: "x")))
        let mixed = sessionBarState(sessions: [streaming, stopped1, stopped2])
        guard case let .multi(state) = mixed else { return XCTFail("expected multi session bar") }
        XCTAssertEqual(state.title, "3 PCs")
        XCTAssertEqual(state.line, "1 streaming · 2 disconnected")
        XCTAssertEqual(state.reconnectAllTitle, "Reconnect 2 PCs")
        XCTAssertEqual(state.entries.count, 3)
        XCTAssertEqual(state.entries[0].openMouseTitle, "Open mouse")
        XCTAssertEqual(state.entries[1].reconnectTitle, "Reconnect")
    }

    /// A PC counts once on the badge, whether it is the session's or a
    /// paired row's; a session with no row of its own counts apart.
    func testTheBadgeCountsAPCOnce() {
        let faltering = ConnectionFact(
            id: "lr",
            name: "Living Room PC",
            address: "192.168.1.24",
            kind: .satellite,
            state: .unsteady(latencyMs: 40, controllers: 2)
        )
        let stopped = SessionFact(id: "lr", pcName: "Living Room PC", pads: 2, latencyMs: 40, phase: .stoppedResponding)
        XCTAssertEqual(connectionsBadge(session: stopped, paired: [faltering]), 1)
        XCTAssertEqual(
            connectionsBadge(session: FactsFixture.stopped, paired: [faltering]),
            2,
            "a session with no row of its own counts apart"
        )
        let failed = SessionFact(id: "lr", pcName: "Living Room PC", pads: 2, latencyMs: nil, phase: .failed(.sessionReplaced))
        XCTAssertEqual(connectionsBadge(session: failed, paired: []), 1)
    }

    func testAPCThatStoppedRespondingOffersReconnect() {
        XCTAssertEqual(
            sessionBarState(FactsFixture.stopped),
            .problem(pcName: "Living Room PC", line: "Stopped responding", reconnect: "Reconnect", connectionId: "")
        )
    }

    func testIdleTimerDisabledComputesMultiPcUnion() {
        let pcA = SessionFact(id: "a", pcName: "Office PC", pads: 2, active: 0, latencyMs: 4, phase: .streaming)
        let pcB = SessionFact(id: "b", pcName: "Living Room PC", pads: 1, active: 1, latencyMs: 5, phase: .streaming)
        XCTAssertTrue(idleTimerDisabled(sessions: [pcA, pcB], preferences: FactsFixture.preferences))
        XCTAssertFalse(idleTimerDisabled(sessions: [pcA], preferences: FactsFixture.preferences))
    }

    /// The scene follows the engine's `screenHeld`: streaming with an active
    /// binding and Keep screen on, and at no other time.
    func testTheScreenStaysOnOnlyWhileStreamingWithAnActiveBindingAndKeepScreenOn() {
        let off = PreferencesFacts(deviceName: "", keepScreenOn: false, dimAfter: .twentySeconds, appearance: .system)
        XCTAssertFalse(idleTimerDisabled(facts: FactsFixture.shell()), "nothing streams")
        XCTAssertTrue(idleTimerDisabled(facts: FactsFixture.shell(session: FactsFixture.streaming())))
        XCTAssertFalse(idleTimerDisabled(facts: FactsFixture.shell(session: FactsFixture.stopped)), "a stopped PC lets the phone lock")
        XCTAssertFalse(idleTimerDisabled(facts: FactsFixture.shell(session: FactsFixture.reconnecting)), "nothing streams yet")
        XCTAssertFalse(
            idleTimerDisabled(facts: FactsFixture.shell(session: FactsFixture.streaming(pads: 0))),
            "a bare connection holds nothing; the phone locks like any other app"
        )
        XCTAssertFalse(
            idleTimerDisabled(facts: FactsFixture.shell(session: FactsFixture.streaming(pads: 2, active: 0))),
            "a binding whose pad is away holds nothing"
        )
        let failed = SessionFact(pcName: "Living Room PC", pads: 1, latencyMs: nil, phase: .failed(.dataPathBlocked))
        XCTAssertFalse(idleTimerDisabled(facts: FactsFixture.shell(session: failed)), "nothing streams")
        XCTAssertFalse(idleTimerDisabled(facts: FactsFixture.shell(session: FactsFixture.streaming(), preferences: off)))
    }

    func testTheAppearanceSettingPicksTheColourScheme() {
        XCTAssertNil(colorScheme(for: .system))
        XCTAssertEqual(colorScheme(for: .light), .light)
        XCTAssertEqual(colorScheme(for: .dark), .dark)
    }

    func testAPushedControllerPageFallsBackToTheGenericTitle() {
        XCTAssertEqual(pageTitle(.controller(id: "pad")), "Controller")
        XCTAssertEqual(pageTitle(.deviceName), "Name on your PC")
    }

    func testTheHelpSupportLicensesAndDiagnosticsPagesAreTitled() {
        XCTAssertEqual(pageTitle(.help), "Help & FAQ")
        XCTAssertEqual(pageTitle(.support), "Support Dish")
        XCTAssertEqual(pageTitle(.licenses), "Open source licenses")
        XCTAssertEqual(pageTitle(.diagnostics), "Diagnostics")
    }

    func testAPushedPCPageFallsBackToTheGenericTitle() {
        XCTAssertEqual(pageTitle(.pcDetail(id: "den")), "PC")
    }

    /// The model's card names the sheet the shell raises; none closes it.
    func testTheModelsCardNamesTheSheetToRaise() {
        let server = DiscoveredServer(name: "Den PC", ip: "192.168.1.40", machineId: "den")
        XCTAssertEqual(pairingSheetId(OpenPairing(server: server, attempt: PairingAttempt(phase: .awaiting))), "mid:den")
        XCTAssertNil(pairingSheetId(nil))
    }

    func testTheDeadZonesPageIsTitled() {
        XCTAssertEqual(pageTitle(.deadZones(id: "pad")), "Dead zones")
    }

    func testShellTabItemsApplyBadgeSolelyToConnectionsTabWithoutVolatileSessionReads() {
        XCTAssertEqual(shellTabItems(connectionsBadge: 0).map(\.badgeCount), [0, 0, 0, 0])
        XCTAssertEqual(shellTabItems(connectionsBadge: 2).map(\.badgeCount), [0, 0, 2, 0])
    }
}

/// The shell on a regular width (an iPad): which tabs split into a list and
/// the page it opens, what a row does in each, and what the detail column
/// shows.
final class ShellSplitMappersTests: XCTestCase {

    private static let pad = ControllerFact(id: "pad", name: "DualSense", link: .usbC, batteryPercent: 84, destination: nil)
    private static let den = ConnectionFact(id: "den", name: "Den PC", address: "192.168.1.40", kind: .satellite, state: .needsPairing)

    func testOnARegularWidthControllersAndConnectionsSplitAndHomeAndSettingsKeepTheirStacks() {
        XCTAssertEqual(Tab.allCases.map { tabLayout($0, width: .regular) }, [.stack, .split, .split, .stack])
        let iPadPortrait = WindowFacts(width: .regular, height: .regular, shape: .portrait, widthPoints: 834, heightPoints: 1194)
        let iPadLandscape = WindowFacts(width: .regular, height: .regular, shape: .landscape, widthPoints: 1194, heightPoints: 834)
        XCTAssertEqual(Tab.allCases.map { tabLayout($0, window: iPadPortrait) }, [.stack, .split, .split, .stack])
        XCTAssertEqual(Tab.allCases.map { tabLayout($0, window: iPadLandscape) }, [.stack, .split, .split, .stack])
    }

    func testCompactHeightAndProMaxLandscapeKeepEveryTabInSinglePaneStack() {
        let proMaxLandscape = WindowFacts(width: .regular, height: .compact, shape: .landscape, widthPoints: 932, heightPoints: 430)
        XCTAssertEqual(
            Tab.allCases.map { tabLayout($0, window: proMaxLandscape) },
            [.stack, .stack, .stack, .stack],
            "Pro Max landscape (regular width, compact height) must not enter NavigationSplitView"
        )
        let shortSplit = WindowFacts(width: .regular, height: .regular, shape: .landscape, widthPoints: 900, heightPoints: 450)
        XCTAssertEqual(
            Tab.allCases.map { tabLayout($0, window: shortSplit) },
            [.stack, .stack, .stack, .stack],
            "heights below 480 pt must not enter NavigationSplitView"
        )
        XCTAssertEqual(Tab.allCases.map { tabLayout($0, width: .regular, height: .compact) }, [.stack, .stack, .stack, .stack])
    }

    func testRootTitleDisplayModeAndTabPageInsetAdaptTo2DWindow() {
        XCTAssertEqual(rootTitleDisplayMode(compactHeight: true), .inline)
        XCTAssertEqual(rootTitleDisplayMode(compactHeight: false), .large)

        let iPad = WindowFacts(width: .regular, height: .regular, shape: .landscape, widthPoints: 1194, heightPoints: 834)
        XCTAssertEqual(tabPageInset(layout: .split, window: iPad), DishSpace.page)
        XCTAssertEqual(tabPageInset(layout: .stack, window: iPad), DishSpace.pageMedium)
        XCTAssertEqual(tabPageInset(layout: .stack, window: .phone), DishSpace.page)
    }

    func testOnACompactWidthEveryTabKeepsItsStack() {
        XCTAssertEqual(Tab.allCases.map { tabLayout($0, width: .compact) }, [.stack, .stack, .stack, .stack])
    }

    func testARowPushesFromAStackAndIsSelectedBesideASplitsList() {
        XCTAssertEqual(rowOpening(.controller(id: "pad"), layout: .stack), .push(.controller(id: "pad")))
        XCTAssertEqual(rowOpening(.pcDetail(id: "den"), layout: .split), .select(.pcDetail(id: "den"), selected: false))
    }

    func testOnlyASplitsListSelectsThePageBesideIt() {
        let selection = Binding<Page?>.constant(.controller(id: "pad"))
        XCTAssertNil(listSelection(selection, layout: .stack), "a stack's rows push")
        XCTAssertEqual(listSelection(selection, layout: .split)?.wrappedValue, .controller(id: "pad"))
    }

    func testARowWithNoPageOpensNothingInEitherLayout() {
        XCTAssertEqual(rowOpening(nil, layout: .stack), .inert)
        XCTAssertEqual(rowOpening(nil, layout: .split), .inert)
    }

    /// A split's row is marked while its page is the one the detail shows.
    func testASplitRowIsMarkedWhileItsPageIsOpen() {
        let den = Page.pcDetail(id: "den")
        XCTAssertEqual(rowOpening(den, layout: .split, selection: den), .select(den, selected: true))
        XCTAssertEqual(rowOpening(den, layout: .split, selection: .pcDetail(id: "attic")), .select(den, selected: false))
        XCTAssertEqual(rowOpening(den, layout: .stack, selection: den), .push(den), "a stack pushes; nothing stays marked")
    }

    func testTheDetailIsThePageTheListOpened() {
        XCTAssertEqual(
            tabDetailState(.controllers, opened: .controller(id: "pad"), facts: FactsFixture.shell()),
            .page(.controller(id: "pad"))
        )
        XCTAssertEqual(
            tabDetailState(.controllers, opened: .support, facts: FactsFixture.shell()),
            .page(.support),
            "the heart opens beside the list"
        )
    }

    func testBeforeAControllerIsOpenedTheDetailInvitesAPick() {
        let state = tabDetailState(.controllers, opened: nil, facts: FactsFixture.shell(controllers: [Self.pad]))
        XCTAssertEqual(state, .pick(title: "Pick a controller", symbol: "gamecontroller"))
    }

    func testBeforeAPCIsOpenedTheDetailInvitesAPick() {
        let state = tabDetailState(.connections, opened: nil, facts: FactsFixture.shell(paired: [Self.den]))
        XCTAssertEqual(state, .pick(title: "Pick a PC", symbol: satelliteSymbol))
    }

    func testWithNothingToOpenTheDetailStaysBlank() {
        XCTAssertEqual(tabDetailState(.controllers, opened: nil, facts: FactsFixture.shell()), .blank)
        let unreadable = ControllerFact(id: "pad", name: "Pad", link: .bluetooth, batteryPercent: nil, destination: nil, supported: false)
        let onlyUnreadable = FactsFixture.shell(controllers: [unreadable])
        XCTAssertEqual(tabDetailState(.controllers, opened: nil, facts: onlyUnreadable), .blank, "a pad Dish cannot read opens nothing")
        let onlyFound = FactsFixture.shell(found: [Self.den])
        XCTAssertEqual(tabDetailState(.connections, opened: nil, facts: onlyFound), .blank, "a PC found but not paired opens nothing")
        XCTAssertEqual(tabDetailState(.settings, opened: nil, facts: FactsFixture.shell(controllers: [Self.pad])), .blank)
    }
}
