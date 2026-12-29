// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation
import XCTest
@testable import Dish

/// Verifies Round-3 iOS/iPadOS mappers & reducers across `D-110` Audio/Video separation,
/// `D-112` Multi-Stream CTAs & Join sheet, Path B 403/429 pairing copy, `NAV-IOS-6..14`,
/// and `LH-XPLAT-12` compact-height responsive sizing.
final class Round3ParityMappersTests: XCTestCase {

    func testD110LiveVideoQuickSettingsExcludesAudioAndHidesSessionModeOnMoonlight() {
        let liveSat = streamQuickSettingsState(
            current: .defaults,
            display: ScreenDisplayMetrics(widthPx: 1920, heightPx: 1080, maxFps: 60),
            isLiveSession: true,
            isSatellite: true
        )
        XCTAssertEqual(liveSat.title, "Video stream")
        XCTAssertFalse(liveSat.showsAudioSection, "D-110: live Video stream must never include audio knobs")
        XCTAssertTrue(liveSat.showsSessionMode)

        let liveMl = streamQuickSettingsState(
            current: .defaults,
            display: ScreenDisplayMetrics(widthPx: 1920, heightPx: 1080, maxFps: 60),
            isLiveSession: true,
            isSatellite: false
        )
        XCTAssertFalse(liveMl.showsSessionMode, "Moonlight PCs must hide Satellite-only Session mode")

        let persistent = streamQuickSettingsState(
            current: .defaults,
            display: ScreenDisplayMetrics(widthPx: 1920, heightPx: 1080, maxFps: 60),
            isLiveSession: false,
            isSatellite: true
        )
        XCTAssertTrue(persistent.showsAudioSection, "Persistent Global/Per-PC/Per-Game settings retain Video + Audio sections")
    }

    func testD110AudioStreamSheetSurfacesFourRoutesCapturedMismatchBannerAndMoonlightCaption() {
        let satFacts = AudioStreamFacts(
            pcId: "den",
            hostSupportsSound: true,
            audioOn: .selfDevice,
            channels: 6,
            capturedChannels: 2,
            outputDeviceName: "AirPods Pro",
            hardwareMaxOutputChannels: 2,
            isMoonlight: false
        )
        var settings = StreamQuickSettings.defaults
        settings.audio = .surround51
        let satState = playAudioStreamSheetState(
            facts: satFacts,
            settings: settings,
            hasLiveOverrides: true,
            canSaveForGame: true
        )
        XCTAssertEqual(satState.routeOptions.map(\.value), [.withScreen, .both, .pcOnly, .off])
        XCTAssertEqual(satState.routeOptions.map(\.title), ["This device only", "Here + PC speakers", "PC speakers only", "Sound off"])
        XCTAssertNotNil(satState.capturedMismatchBanner)
        XCTAssertNil(satState.moonlightRoutingNote)

        let mlFacts = AudioStreamFacts(pcId: "ml-1", hostSupportsSound: true, isMoonlight: true)
        let mlState = playAudioStreamSheetState(facts: mlFacts, settings: .defaults, hasLiveOverrides: false, canSaveForGame: false)
        XCTAssertEqual(mlState.moonlightRoutingNote, "PC sound routing is set on your Moonlight PC.")
        XCTAssertNil(mlState.capturedMismatchBanner)
    }

    func testD112PlayCardMultiStreamTruthTableNeverShowsDestructiveStopForOtherViewer() {
        let apps = [
            ScreenAppDto(id: "desktop", kind: "desktop", name: "Desktop"),
            ScreenAppDto(id: "hades2", kind: "game", name: "Hades II", running: true)
        ]
        var otherState = ScreenStateResponse()
        otherState.apps = apps
        otherState.app = ScreenCurrentAppDto(id: "hades2", state: "running")
        otherState.video = ScreenVideoLocationDto(on: "other")
        otherState.multiStream = MultiStreamMetaDto(
            enabled: true,
            activeVideoStreams: 2,
            otherActiveVideoStreams: 2
        )
        let otherFact = PcScreenFact(
            id: "den",
            pcName: "Den PC",
            speaksProtocol8: true,
            linkState: .connected,
            soundSupported: true,
            screenGranted: true,
            state: otherState
        )
        let otherCard = playCardState(otherFact, connection: nil)
        XCTAssertEqual(otherCard.status.text, "Live · Hades II · 2 viewers")
        XCTAssertEqual(otherCard.primaryButton?.title, "Join stream")
        XCTAssertNil(otherCard.secondaryButton, "Never show destructive bare Stop when another device is streaming")

        var selfState = otherState
        selfState.video = ScreenVideoLocationDto(on: "self")
        selfState.multiStream = MultiStreamMetaDto(enabled: true, activeVideoStreams: 1, otherActiveVideoStreams: 0)
        let selfFact = PcScreenFact(
            id: "den",
            pcName: "Den PC",
            speaksProtocol8: true,
            linkState: .connected,
            soundSupported: true,
            screenGranted: true,
            state: selfState
        )
        let selfCard = playCardState(selfFact, connection: nil)
        XCTAssertEqual(selfCard.status.text, "Showing here")
        XCTAssertEqual(selfCard.primaryButton?.title, "Return to stream")
        XCTAssertEqual(selfCard.secondaryButton?.title, "Leave stream")

        var castState = otherState
        castState.video = ScreenVideoLocationDto(on: "cast", target: "tv1", name: "Living Room TV", sentBy: "self")
        let castFact = PcScreenFact(
            id: "den",
            pcName: "Den PC",
            speaksProtocol8: true,
            linkState: .connected,
            soundSupported: true,
            screenGranted: true,
            state: castState
        )
        let castCard = playCardState(castFact, connection: nil)
        XCTAssertEqual(castCard.status.text, "Live on Living Room TV")
        XCTAssertEqual(castCard.primaryButton?.title, "Open remote")
        XCTAssertEqual(castCard.secondaryButton?.title, "Stop casting")
    }

    func testMultiStreamJoinSheetReasonCopyUnusedMonitorsAndViewerCountCloseConfirm() {
        let displays = [
            HostDisplayDto(id: "disp-0", name: "Main Monitor", width: 2560, height: 1440, refreshHz: 144, primary: true, attachCount: 1),
            HostDisplayDto(id: "disp-1", name: "Side Monitor", width: 1920, height: 1080, refreshHz: 60, primary: false, attachCount: 0)
        ]
        let outdated = MultiStreamFacts(
            enabled: true,
            isAdmin: true,
            canCreateVirtualDisplayFlag: false,
            separateScreenReason: "driver_outdated",
            virtualDisplayDriver: VirtualDisplayDriverDto(installed: true, versionState: .outdated),
            displays: displays
        )
        let join = multiStreamJoinSheetState(pcName: "Den PC", facts: outdated)
        XCTAssertEqual(join.watchTogetherDisplayId, "disp-0")
        XCTAssertEqual(join.unusedPhysicalDisplays.map(\.id), ["disp-1"])
        XCTAssertFalse(join.ownVirtualEnabled)
        XCTAssertEqual(join.ownVirtualLimitNote, "Update the virtual display driver on this PC to start a separate screen.")
        XCTAssertNotNil(join.takeOverTitle)

        let roster = streamRosterSheetState(facts: outdated)
        XCTAssertEqual(roster.leaveStreamTitle, "Leave stream")
        XCTAssertEqual(roster.panicActionTitle, "Pause guest input")

        let close = closeAppConfirmState(appId: "hades2", appName: "Hades II", pictureFollowsApp: true, activeViewerCount: 3)
        XCTAssertEqual(close.message, "Closes Hades II for all 3 viewers. Unsaved progress may be lost.")
    }

    func testNavigationMachineRound3ActionsAndCompactHeightResponsiveLayout() {
        let start = NavigationState(
            tab: .connections,
            paths: [
                .home: [.pcDetail(id: "old-id"), .editBinding(controllerId: "pad-1", preselectedPcId: nil)],
                .connections: [.pcDetail(id: "old-id"), .gameLibrary(pcId: "old-id")]
            ]
        )
        let rebound = reduceNavigation(start, .rebindConnectionId(from: "old-id", to: "new-id")).state
        XCTAssertEqual(rebound.path(of: .connections), [.pcDetail(id: "new-id"), .gameLibrary(pcId: "new-id")])
        XCTAssertEqual(rebound.path(of: .home).first, .pcDetail(id: "new-id"))

        // switchTab never unwinds existing tab stack.
        let switched = reduceNavigation(rebound, .switchTab(.connections)).state
        XCTAssertEqual(switched.path(of: .connections).count, 2)

        // Scrubbing stale controller and connection pages across all tabs (NAV-IOS-13).
        let noPad = reduceNavigation(rebound, .removePagesForController(id: "pad-1")).state
        XCTAssertEqual(noPad.path(of: .home), [.pcDetail(id: "new-id")])
        let noPc = reduceNavigation(noPad, .removePagesForConnection(id: "new-id")).state
        XCTAssertTrue(noPc.path(of: .home).isEmpty)
        XCTAssertTrue(noPc.path(of: .connections).isEmpty)

        // LH-XPLAT-12: landscape phone clamps Setup column & hides tab bar on EditBinding.
        XCTAssertEqual(setupColumn(.medium), DishSize.setupColumn)
        XCTAssertNil(setupColumn(.compact))
        XCTAssertTrue(showsControllerBackGuard(shouldGuardLeave: true, tabLayout: .split, detailPathNotEmpty: true))
        XCTAssertFalse(showsControllerBackGuard(shouldGuardLeave: true, tabLayout: .split, detailPathNotEmpty: false))
    }

    func testPathB403And429PairingCopyAndDishUrlRouterParity() throws {
        let closedAttempt = PairingAttempt(clientPin: "1234", phase: .pairingWindowClosed, elapsedMs: 1000)
        let closedReq = try XCTUnwrap(pairRequestState(closedAttempt, name: "Den PC", deviceName: "iPhone", timeoutMs: 120_000))
        XCTAssertEqual(closedReq.status, "Click Open pairing window in Satellite on Den PC first, or enter its PIN above.")
        XCTAssertFalse(closedReq.waiting)

        let rateAttempt = PairingAttempt(clientPin: "1234", phase: .rateLimited(retryAfterSec: 15), elapsedMs: 1000)
        let rateReq = try XCTUnwrap(pairRequestState(rateAttempt, name: "Den PC", deviceName: "iPhone", timeoutMs: 120_000))
        XCTAssertEqual(rateReq.status, "Too many pairing requests on Den PC. Wait 15 seconds and try again.")
        XCTAssertFalse(rateReq.waiting)

        let url = try XCTUnwrap(URL(string: "dish://pair-relay?v=1&host=10.0.0.5&pc=Studio&code=9876&protocol=satellite"))
        XCTAssertEqual(
            parseDishURL(url),
            .pairRelay(PairRelayPayload(version: 1, hostAddress: "10.0.0.5", pcName: "Studio", pin: "9876", transport: .satellite))
        )
    }
}
