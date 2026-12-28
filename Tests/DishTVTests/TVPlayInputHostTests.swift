// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import XCTest

final class TVPlayInputHostTests: XCTestCase {

    func testMenuActionNeverExitsStreamAndFollowsDrawerPrecedence() {
        XCTAssertEqual(
            TVPlayInputPolicy.menuAction(overlayVisible: false, drawerOrDialogOpen: false),
            .summonOverlay
        )
        XCTAssertEqual(
            TVPlayInputPolicy.menuAction(overlayVisible: true, drawerOrDialogOpen: false),
            .dismissOverlay
        )
        XCTAssertEqual(
            TVPlayInputPolicy.menuAction(overlayVisible: true, drawerOrDialogOpen: true),
            .closeDrawer
        )
        XCTAssertEqual(
            TVPlayInputPolicy.menuAction(overlayVisible: false, drawerOrDialogOpen: true),
            .closeDrawer
        )
    }

    func testControllerUserInteractionDisabledDuringUnobstructedPlayAndEnabledOnOverlay() {
        XCTAssertFalse(
            TVPlayInputPolicy.shouldEnableControllerUserInteraction(
                overlayVisible: false,
                drawerOrDialogOpen: false,
                inputMode: .game
            )
        )
        XCTAssertFalse(
            TVPlayInputPolicy.shouldEnableControllerUserInteraction(
                overlayVisible: false,
                drawerOrDialogOpen: false,
                inputMode: .desktop
            )
        )
        XCTAssertTrue(
            TVPlayInputPolicy.shouldEnableControllerUserInteraction(
                overlayVisible: true,
                drawerOrDialogOpen: false,
                inputMode: .game
            )
        )
        XCTAssertTrue(
            TVPlayInputPolicy.shouldEnableControllerUserInteraction(
                overlayVisible: false,
                drawerOrDialogOpen: true,
                inputMode: .game
            )
        )
    }

    func testControllerOverlayChordAndHoldStartModeToggle() {
        var machine = TVControllerChordMachine()
        let first = machine.step(leftShoulder: true, rightShoulder: true, selectPressed: true, startPressed: true, nowMs: 100)
        XCTAssertTrue(first.summonOverlay)
        XCTAssertFalse(first.toggleInputMode)

        // Holding all four stays latched and does not re-fire.
        let held = machine.step(leftShoulder: true, rightShoulder: true, selectPressed: true, startPressed: true, nowMs: 250)
        XCTAssertFalse(held.summonOverlay)
        XCTAssertFalse(held.toggleInputMode)

        // Release, then hold Start alone for 800 ms to toggle Game <-> Desktop mode.
        _ = machine.step(leftShoulder: false, rightShoulder: false, selectPressed: false, startPressed: false, nowMs: 300)
        let beginHold = machine.step(leftShoulder: false, rightShoulder: false, selectPressed: false, startPressed: true, nowMs: 400)
        XCTAssertFalse(beginHold.toggleInputMode)
        let beforeThreshold = machine.step(leftShoulder: false, rightShoulder: false, selectPressed: false, startPressed: true, nowMs: 1150)
        XCTAssertFalse(beforeThreshold.toggleInputMode)
        let atThreshold = machine.step(leftShoulder: false, rightShoulder: false, selectPressed: false, startPressed: true, nowMs: 1200)
        XCTAssertTrue(atThreshold.toggleInputMode)
        XCTAssertFalse(atThreshold.summonOverlay)
    }

    func testSiriRemoteVirtualCursorTracksRelativeDeltas() {
        var tracker = TVSiriRemoteCursorTracker()
        XCTAssertNil(tracker.update(x: 0.0, y: 0.0, touching: true))
        let moved = tracker.update(x: 0.25, y: 0.1, touching: true)
        XCTAssertNotNil(moved)
        XCTAssertGreaterThan(moved?.dx ?? 0, 0)
        XCTAssertLessThan(moved?.dy ?? 0, 0) // Up on touchpad moves cursor up (-dy)
        XCTAssertNil(tracker.update(x: 0, y: 0, touching: false))
    }

    func testPlayLanesCapFourTilesWithAllAppsOverflowAndWakeAction() {
        let offlinePc = ConnectionFact(
            id: "mid:sleep",
            name: "Den PC",
            address: "192.168.1.50",
            kind: .satellite,
            state: .offline(lastSeen: nil)
        )
        let apps = (1 ... 5).map { idx in
            RememberedScreenApp(id: "app-\(idx)", kind: idx == 1 ? "desktop" : "game", name: "App \(idx)")
        }
        let screenPc = PcScreenFact(
            id: "mid:sleep",
            pcName: "Den PC",
            linkState: .saved,
            rememberedApps: apps
        )
        let lanes = tvPlayLanes(
            paired: [offlinePc],
            screenPcs: [screenPc],
            wakingPcIds: [],
            macResolver: { $0 == "mid:sleep" }
        )
        XCTAssertEqual(lanes.count, 1)
        XCTAssertEqual(lanes[0].tiles.count, 4)
        XCTAssertTrue(lanes[0].tiles[3].isAllApps)
        XCTAssertEqual(lanes[0].headerAction, .wake(pcId: "mid:sleep", waking: false))
        XCTAssertTrue(lanes[0].canWakeOnPlay)
    }

    func testPlayLanesFilterHiddenAppsAndFallbackUnavailableHeroArt() {
        let satPc = ConnectionFact(
            id: "mid:sat",
            name: "Satellite PC",
            address: "192.168.1.50",
            kind: .satellite,
            state: .online(latencyMs: 2, controllers: 0)
        )
        var satState = ScreenStateResponse()
        satState.apps = [
            ScreenAppDto(id: "desktop", kind: "desktop", name: "Desktop"),
            ScreenAppDto(
                id: "steamBigPicture",
                kind: "steamBigPicture",
                name: "Steam Big Picture",
                hasArt: true,
                art: ScreenAppArtDto(
                    cover: ScreenAppArtVariantDto(available: true, etag: "\"c1\""),
                    hero: ScreenAppArtVariantDto(available: false)
                )
            ),
            ScreenAppDto(id: "hidden-app", kind: "game", name: "Hidden", hidden: true)
        ]
        let satScreen = PcScreenFact(id: "mid:sat", pcName: "Satellite PC", linkState: .connected, state: satState)
        let lanes = tvPlayLanes(paired: [satPc], screenPcs: [satScreen], wakingPcIds: [], macResolver: { _ in false })
        XCTAssertEqual(lanes[0].tiles.map(\.appId), ["desktop", "steamBigPicture"])
        XCTAssertEqual(lanes[0].tiles[1].artworkRequest?.kind, .cover)
        XCTAssertEqual(lanes[0].tiles[1].heroRequest?.kind, .cover)
    }

    func testPlayLanesIncludeMoonlightHostAppsWithAllAppsOverflow() {
        let mlPc = ConnectionFact(
            id: "ml:sunshine",
            name: "Sunshine PC",
            address: "192.168.1.60",
            kind: .moonlight,
            state: .online(latencyMs: 3, controllers: 0)
        )
        let mlApps = (1 ... 5).map { idx in
            ScreenAppDto(id: "ml-\(idx)", kind: "game", name: "Moonlight Game \(idx)", source: "moonlight", hasArt: true)
        }
        let lanes = tvPlayLanes(
            paired: [mlPc],
            screenPcs: [],
            moonlightAppsByPc: ["ml:sunshine": mlApps],
            wakingPcIds: [],
            macResolver: { _ in false }
        )
        XCTAssertEqual(lanes.count, 1)
        XCTAssertEqual(lanes[0].tiles.count, 4)
        XCTAssertEqual(lanes[0].tiles.prefix(3).map(\.appId), ["ml-1", "ml-2", "ml-3"])
        XCTAssertTrue(lanes[0].tiles[3].isAllApps)
    }

    func testTelemetryHudFormatsOffCompactAndFullModes() {
        let stats = ScreenStreamStats(
            width: 3840,
            height: 2160,
            fps: 60,
            latencyMs: 9,
            rttMs: 2,
            decodeMs: 3,
            bitsPerSecond: 45_000_000,
            lossPercent: 0.0,
            codec: "hevc",
            hasPicture: true,
            hdr10: true
        )
        XCTAssertEqual(tvTelemetryLines(mode: .off, stats: stats, audioState: .soundOn), [])
        let compact = tvTelemetryLines(mode: .compact, stats: stats, audioState: .soundOn, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(compact.count, 2)
        XCTAssertTrue(compact[0].contains("3840×2160"))
        XCTAssertTrue(compact[0].contains("HDR10"))

        let full = tvTelemetryLines(mode: .full, stats: stats, audioState: .soundOn, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(full.count, 3)
        XCTAssertTrue(full[1].contains("RTT 2 ms"))
        XCTAssertTrue(full[1].contains("dec 3 ms"))
    }
}
