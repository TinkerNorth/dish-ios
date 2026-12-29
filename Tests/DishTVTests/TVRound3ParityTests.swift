// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import Foundation
import XCTest

/// Verifies Round-3 Apple TV (`DishTV`) shell navigation (`NAV-TVOS-5..12`),
/// Multi-Stream Play Lanes & Join Drawer (`MS-TVOS-01..03`), and Path B 403/429 UI copy.
final class TVRound3ParityTests: XCTestCase {

    @MainActor
    func testDismissModalIfMatchesPreventsAddPcFromClobberingPairSheet() {
        let shell = TVShellState()
        shell.openAddPc()
        XCTAssertEqual(shell.activeModal, .addPc)

        // Probe succeeds and opens Pair sheet before TVAddPcSheet's onDismiss runs.
        shell.openPair(serverId: "den")
        shell.dismissModal(if: .addPc)
        XCTAssertEqual(shell.activeModal, .pair(serverId: "den"), "NAV-TVOS-5: addPc dismiss must not clobber pair")

        shell.dismissModal(if: .pair(serverId: "den"))
        XCTAssertNil(shell.activeModal)
    }

    func testTvPlayLanesShowLiveStatusAndJoinActionWithoutDestructiveStopWhenOtherStreams() {
        let pc = ConnectionFact(
            id: "den",
            name: "Den PC",
            address: "192.168.1.40",
            kind: .satellite,
            state: .online(latencyMs: 3, controllers: 1)
        )
        var otherState = ScreenStateResponse()
        otherState.apps = [
            ScreenAppDto(id: "desktop", kind: "desktop", name: "Desktop"),
            ScreenAppDto(id: "hades2", kind: "game", name: "Hades II", running: true)
        ]
        otherState.app = ScreenCurrentAppDto(id: "hades2", state: "running")
        otherState.video = ScreenVideoLocationDto(on: "other")
        otherState.multiStream = MultiStreamMetaDto(enabled: true, activeVideoStreams: 2, otherActiveVideoStreams: 2)

        let screenPc = PcScreenFact(
            id: "den",
            pcName: "Den PC",
            speaksProtocol8: true,
            linkState: .connected,
            screenGranted: true,
            state: otherState
        )
        let lanes = tvPlayLanes(paired: [pc], screenPcs: [screenPc], wakingPcIds: [], macResolver: { _ in false })
        XCTAssertEqual(lanes.count, 1)
        XCTAssertEqual(lanes[0].statusText, "Live · Hades II · 2 viewers")
        XCTAssertEqual(lanes[0].headerAction, .joinStream(pcId: "den"))
        XCTAssertEqual(tvResolvePlayCta(screen: screenPc, appId: "hades2"), "Join stream")
        XCTAssertEqual(
            tvCloseAppConfirmMessage(appName: "Hades II", screen: screenPc),
            "Closes Hades II for all 2 viewers. Unsaved progress may be lost."
        )
    }

    func testTvMultiStreamJoinStateResolvesUnusedPhysicalMonitorsDriverReasonsAndAdminTakeOver() {
        let displays = [
            HostDisplayDto(id: "disp-0", name: "Primary", width: 3840, height: 2160, refreshHz: 60, primary: true, attachCount: 1),
            HostDisplayDto(id: "disp-1", name: "Second Monitor", width: 1920, height: 1080, refreshHz: 60, primary: false, attachCount: 0)
        ]
        let guestFacts = MultiStreamFacts(
            enabled: true,
            isAdmin: false,
            canCreateVirtualDisplayFlag: false,
            separateScreenReason: "driver_not_installed",
            displays: displays
        )
        let guestState = tvMultiStreamJoinState(pcName: "Den PC", facts: guestFacts)
        XCTAssertEqual(guestState.joinDisplayId, "disp-0")
        XCTAssertEqual(guestState.unusedPhysicalDisplays.map(\.id), ["disp-1"])
        XCTAssertFalse(guestState.startNewEnabled)
        XCTAssertEqual(
            guestState.startNewDisabledNote,
            "Install the virtual display driver on this PC to start a separate screen."
        )
        XCTAssertNil(guestState.takeOverTitle, "Guest must never see Take over screen")

        let adminFacts = MultiStreamFacts(
            enabled: true,
            isAdmin: true,
            canCreateVirtualDisplayFlag: true,
            displays: displays
        )
        let adminState = tvMultiStreamJoinState(pcName: "Den PC", facts: adminFacts)
        XCTAssertTrue(adminState.startNewEnabled)
        XCTAssertNil(adminState.startNewDisabledNote)
        XCTAssertNotNil(adminState.takeOverTitle)
    }

    func testTvPairSheetSurfacesPathB403WindowClosedAnd429RateLimitedCopy() {
        let server = DiscoveredServer(name: "Den PC", ip: "192.168.1.40", machineId: "den")

        let closedAttempt = PairingAttempt(clientPin: "4821", phase: .pairingWindowClosed, elapsedMs: 1000)
        let closedState = tvPairSheetViewState(
            pairing: OpenPairing(server: server, attempt: closedAttempt, requestTimeoutMs: 120_000),
            moonlight: nil,
            serverId: server.id,
            deviceName: "Living Room TV"
        )
        guard case let .satellite(closedSat) = closedState.kind else {
            return XCTFail("Expected satellite pair state")
        }
        XCTAssertFalse(closedSat.pathBWaiting)
        XCTAssertEqual(
            closedSat.pathBStatus,
            "Click Open pairing window in Satellite on Den PC first, or enter its PIN above."
        )
        XCTAssertNotNil(closedSat.pathBRetryTitle)

        let rateAttempt = PairingAttempt(clientPin: "4821", phase: .rateLimited(retryAfterSec: 20), elapsedMs: 1000)
        let rateState = tvPairSheetViewState(
            pairing: OpenPairing(server: server, attempt: rateAttempt, requestTimeoutMs: 120_000),
            moonlight: nil,
            serverId: server.id,
            deviceName: "Living Room TV"
        )
        guard case let .satellite(rateSat) = rateState.kind else {
            return XCTFail("Expected satellite pair state")
        }
        XCTAssertFalse(rateSat.pathBWaiting)
        XCTAssertEqual(rateSat.pathBStatus, "Too many pairing requests on Den PC. Wait 20 seconds and try again.")
    }
}
