// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// A stream's sound on this device: the mute kept per PC and what a route
/// means on a Moonlight host, over a screen manager no PC answers.
@MainActor
final class PlayAudioCoordinatorTests: XCTestCase {

    @MainActor
    private struct Rig {
        let audio: PlayAudioCoordinator
        let network: NetworkStack
        let overlayTicker: ManualTicker
    }

    private func makeRig() throws -> Rig {
        let network = try TestNetwork.stack(defaults: TestDefaults.fresh(self))
        let overlayTicker = ManualTicker()
        let overlay = PlayOverlayController(ticker: overlayTicker, isActivePicture: { true })
        overlay.summon()
        let screen = ScreenSessionManager(
            restGateway: FakeScreenRestGateway(),
            audioOutput: FakeAudioOutput(channels: 2, deviceName: ""),
            hardwareCaps: FakeHardwareCaps(codecs: ["h264"], chroma444: false),
            makeTicker: ManualTickers().make
        )
        return Rig(
            audio: PlayAudioCoordinator(network: network, screen: screen, playOverlay: overlay),
            network: network,
            overlayTicker: overlayTicker
        )
    }

    func testAMuteIsKeptForItsPCAndCountsAsUsingTheBar() throws {
        let rig = try makeRig()
        XCTAssertFalse(rig.audio.isMuted(for: "den"))
        XCTAssertEqual(rig.overlayTicker.starts.count, 1, "the bar is up and waiting to hide")

        rig.audio.setMuted(true, for: "den")

        XCTAssertTrue(rig.audio.isMuted(for: "den"))
        XCTAssertFalse(rig.audio.isMuted(for: "office"))
        XCTAssertEqual(rig.overlayTicker.starts.count, 2, "the bar's four seconds start again")

        rig.audio.setMuted(false, for: "den")
        XCTAssertFalse(rig.audio.isMuted(for: "den"))
    }

    func testOnAMoonlightHostARouteIsSoundHereOrNone() throws {
        let rig = try makeRig()
        let host = MoonlightHostStore.idPrefix + "10.0.0.9"

        rig.audio.setRoute(.off, for: host)
        XCTAssertTrue(rig.audio.isMuted(for: host))

        for route in [PlayAudioRouteChoice.withScreen, .bringHere, .both, .pcOnly] {
            rig.audio.setMuted(true, for: host)
            rig.audio.setRoute(route, for: host)
            XCTAssertFalse(rig.audio.isMuted(for: host), "\(route) leaves the sound on here")
        }
    }

    func testBringingAPCsSoundHereUnmutesItAndSendingItAwayLeavesTheMuteAlone() throws {
        let rig = try makeRig()
        rig.audio.setMuted(true, for: "den")

        rig.audio.setRoute(.pcOnly, for: "den")
        XCTAssertTrue(rig.audio.isMuted(for: "den"))

        rig.audio.setRoute(.withScreen, for: "den")
        XCTAssertFalse(rig.audio.isMuted(for: "den"))
    }
}
