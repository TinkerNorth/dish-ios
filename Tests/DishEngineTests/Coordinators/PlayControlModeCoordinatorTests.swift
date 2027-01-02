// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// The touch controls of a play session, over a pad source, the hub of a
/// pool with no socket behind it and the test's own defaults.
@MainActor
final class PlayControlModeCoordinatorTests: XCTestCase {

    @MainActor
    private struct Rig {
        let modes: PlayControlModeCoordinator
        let pads: ControllerStack
        let network: NetworkStack
        let arrange: PadArrangeStore
    }

    private func makeRig(pads slots: [ControllerSlot] = []) throws -> Rig {
        let defaults = try TestDefaults.fresh(self)
        let pads = ControllerStack(source: FakeControllerSource(slots: slots), defaults: defaults)
        let network = TestNetwork.stack(defaults: defaults)
        let arrange = PadArrangeStore(defaults: defaults)
        return Rig(
            modes: PlayControlModeCoordinator(pads: pads, hub: network.hub, padArrange: arrange),
            pads: pads,
            network: network,
            arrange: arrange
        )
    }

    private func picture(_ pcId: String?, _ appId: String? = "elden", desktop: Bool = false) -> ActivePictureFacts {
        ActivePictureFacts(pcId: pcId, appId: appId, appIsDesktop: desktop)
    }

    private func bindOnScreenPad(to pcId: String, in network: NetworkStack) {
        XCTAssertTrue(network.hub.bind(slotId: onScreenSlotId, connectionId: pcId, capabilities: .none, emulateAs: .xboxWireless))
    }

    func testWithNothingPickedASessionShowsWhatTheDeviceSuggests() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den").id

        XCTAssertEqual(rig.modes.resolved(for: den, appId: "elden", isDesktop: false), .none)
        XCTAssertEqual(rig.modes.resolved(for: den, appId: nil, isDesktop: true), .trackpad, "a phone points at a desktop with a trackpad")
        rig.modes.readPlatformFamily = { .iPad }
        XCTAssertEqual(rig.modes.resolved(for: den, appId: nil, isDesktop: true), .directTouch)

        bindOnScreenPad(to: den, in: rig.network)
        XCTAssertEqual(rig.modes.resolved(for: den, appId: "elden", isDesktop: false), .gamepad, "the bound on-screen pad is shown")
        XCTAssertEqual(rig.modes.resolved(for: "office", appId: "elden", isDesktop: false), .none, "it is bound to the other PC")
    }

    func testAPhysicalPadMeansNoOnScreenPad() throws {
        let rig = try makeRig(pads: [SatelliteModelFixture.pad])
        let den = rig.network.poolSatellite("den").id
        bindOnScreenPad(to: den, in: rig.network)

        XCTAssertEqual(rig.modes.resolved(for: den, appId: "elden", isDesktop: false), .none)
    }

    func testAPickHoldsForItsGameIsRememberedAndBindsTheOnScreenPadItShows() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den").id
        var bound: [String] = []
        rig.modes.onBind = { bound.append("\($0) to \($1)") }

        rig.modes.remember(.hybrid, for: picture(den))

        XCTAssertEqual(rig.modes.resolved(for: den, appId: "elden", isDesktop: false), .hybrid)
        XCTAssertEqual(rig.modes.resolved(for: den, appId: "hades", isDesktop: false), .none, "a pick belongs to its game")
        XCTAssertEqual(rig.arrange.rememberedControlMode(forAppKey: "\(den)::elden"), .hybrid)
        XCTAssertEqual(bound, ["\(onScreenSlotId) to \(den)"])

        rig.modes.remember(.trackpad, for: picture(den, nil))
        XCTAssertEqual(rig.arrange.rememberedControlMode(forAppKey: "\(den)::default"), .trackpad)
        XCTAssertEqual(bound.count, 1, "a mode without a pad binds none")

        bindOnScreenPad(to: den, in: rig.network)
        rig.modes.remember(.gamepad, for: picture(den, "hades"))
        XCTAssertEqual(bound.count, 1, "a pad that is bound is not bound again")
    }

    func testAnArrivingPhysicalPadTakesTheOnScreenPadAwayForThisSessionOnly() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den").id
        rig.modes.remember(.gamepad, for: picture(den))

        XCTAssertTrue(rig.modes.hideGamepadForPhysicalController(for: picture(den)))
        XCTAssertEqual(rig.modes.resolved(for: den, appId: "elden", isDesktop: false), .none)
        XCTAssertFalse(rig.modes.hideGamepadForPhysicalController(for: picture(den)), "nothing left to take")
        XCTAssertEqual(rig.arrange.rememberedControlMode(forAppKey: "\(den)::elden"), .gamepad, "what was picked for the game stays")

        rig.modes.endSession(on: den)
        XCTAssertEqual(rig.modes.resolved(for: den, appId: "elden", isDesktop: false), .gamepad, "the next session starts from the pick")
    }

    func testEndingAPCsSessionForgetsItsPicksAndNoOtherPCs() throws {
        let rig = try makeRig()
        rig.modes.remember(.gamepad, for: picture("den"))
        rig.modes.remember(.gamepad, for: picture("office"))
        rig.modes.hideGamepadForPhysicalController(for: picture("den"))
        rig.modes.hideGamepadForPhysicalController(for: picture("office"))

        rig.modes.endSession(on: "den")

        XCTAssertEqual(rig.modes.resolved(for: "den", appId: "elden", isDesktop: false), .gamepad)
        XCTAssertEqual(rig.modes.resolved(for: "office", appId: "elden", isDesktop: false), .none)
    }

    func testThereIsNoModeWithoutAPicture() throws {
        let rig = try makeRig()

        XCTAssertNil(rig.modes.active(for: ActivePictureFacts()))
        XCTAssertEqual(rig.modes.active(for: ActivePictureFacts(pcId: "den", appId: "desk", appIsDesktop: true)), .trackpad)
    }

    /// The play cover hands over the picture it draws; whether a PC stands
    /// behind it is decided here.
    func testAPictureWithoutAPCRemembersNothingBindsNothingAndHasNoPadToHide() throws {
        let rig = try makeRig()
        var bound = 0
        rig.modes.onBind = { _, _ in bound += 1 }

        rig.modes.remember(.gamepad, for: picture(nil))
        XCTAssertEqual(rig.modes.resolved(for: "", appId: "elden", isDesktop: false), .none)
        XCTAssertNil(rig.arrange.rememberedControlMode(forAppKey: "::elden"))
        XCTAssertEqual(bound, 0)
        XCTAssertFalse(rig.modes.hideGamepadForPhysicalController(for: picture(nil)))
    }

    func testForgettingAndMigratingPcUpdatesStoredControlModesAndPerPcEmulation() throws {
        let rig = try makeRig()
        rig.modes.remember(.hybrid, for: picture("pc-old", "hades"))
        rig.pads.perPcEmulation.remember(.xboxWireless, slotId: "pad-a", connectionId: "pc-old")

        rig.modes.migratePcId(from: "pc-old", to: "pc-new")
        XCTAssertEqual(rig.arrange.rememberedControlMode(forAppKey: "pc-new::hades"), .hybrid)
        XCTAssertNil(rig.arrange.rememberedControlMode(forAppKey: "pc-old::hades"))

        rig.pads.perPcEmulation.remember(.xboxWireless, slotId: "pad-a", connectionId: "pc-new")
        rig.modes.forgetPc("pc-new")
        XCTAssertNil(rig.arrange.rememberedControlMode(forAppKey: "pc-new::hades"))
        XCTAssertNil(rig.pads.perPcEmulation.remembered(slotId: "pad-a", connectionId: "pc-new"))
    }
}
