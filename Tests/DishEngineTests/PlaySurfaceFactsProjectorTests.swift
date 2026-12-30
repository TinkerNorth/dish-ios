// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import XCTest
@testable import DishEngine

/// The play surface's facts, projected from a state the test moves by hand:
/// no coordinator, no container.
@MainActor
final class PlaySurfaceFactsProjectorTests: XCTestCase {

    @MainActor
    private struct Rig {
        let facts: PlaySurfaceFactsProjector
        let state: PlaySurfaceState
        let pads: ControllerStack
        let network: NetworkStack
        let arrange: PadArrangeStore
        let linkLost: StateSource<Bool>
    }

    private func makeRig(motionSensor: Bool = true) throws -> Rig {
        let defaults = try TestDefaults.fresh(self)
        let pads = ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad]), defaults: defaults)
        let network = TestNetwork.stack(defaults: defaults)
        let arrange = PadArrangeStore(defaults: defaults)
        let onScreen = OnScreenPad(
            feed: pads.source.processor.feed(for: onScreenSlotId),
            ticker: ManualTicker(),
            sensor: FakeMotionSensor(available: motionSensor)
        )
        let linkLost = StateSource<Bool>(initial: false)
        let state = PlaySurfaceState(linkLost: linkLost)
        let facts = PlaySurfaceFactsProjector(pads: pads, network: network, padArrange: arrange, onScreen: onScreen, state: state)
        return Rig(facts: facts, state: state, pads: pads, network: network, arrange: arrange, linkLost: linkLost)
    }

    func testThereAreNoPlayFactsUntilAScreenIsUp() throws {
        let rig = try makeRig()
        XCTAssertNil(rig.facts.playFacts)

        rig.state.screen.setState(.gamepad)

        let facts = try XCTUnwrap(rig.facts.playFacts)
        XCTAssertEqual(facts.screen, .gamepad)
        XCTAssertEqual(facts.target, .onScreen)
        XCTAssertNil(facts.destination)
        XCTAssertNil(facts.targetConnectionId)
        XCTAssertFalse(facts.linkLost)
    }

    func testThePlayFactsNameTheAimedPadItsPCAndTheLostLink() throws {
        let rig = try makeRig()
        let pad = SatelliteModelFixture.pad
        let den = rig.network.poolSatellite("den")
        XCTAssertTrue(rig.network.hub.bind(slotId: pad.id, connectionId: den.id, capabilities: pad.capabilities, emulateAs: .dualSense))
        rig.facts.readDestination = { DestinationFact(id: den.id, name: "Den PC for \($0)", health: .lost) }
        rig.state.target.setState(pad.id)
        rig.state.screen.setState(.touchpad)
        rig.linkLost.setState(true)

        let facts = try XCTUnwrap(rig.facts.playFacts)

        XCTAssertEqual(facts.target, .pad(id: pad.id, name: pad.name))
        XCTAssertEqual(facts.targetConnectionId, den.id)
        XCTAssertEqual(facts.destination?.name, "Den PC for \(pad.id)")
        XCTAssertTrue(facts.linkLost)
        XCTAssertEqual(rig.facts.activePlayConnectionId, den.id)
    }

    func testAPointerAimedAtAPCWinsOverTheAimedPad() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den")
        rig.state.pointerConnectionId.setState(den.id)
        rig.state.screen.setState(.mouse)

        let facts = try XCTUnwrap(rig.facts.playFacts)

        XCTAssertEqual(facts.targetConnectionId, den.id)
        XCTAssertEqual(facts.destination?.id, den.id)
        XCTAssertFalse(facts.pointerRefused)
    }

    func testThePhoneLendsItsSurfaceOnlyToThePadItIsAimedAtAndOnlyWithoutAPointer() throws {
        let rig = try makeRig()
        let pad = SatelliteModelFixture.pad.id
        rig.state.target.setState(pad)

        rig.state.screen.setState(.touchpad)
        XCTAssertEqual(rig.facts.phoneSurface(on: pad), .touchpad)
        XCTAssertNil(rig.facts.phoneSurface(on: onScreenSlotId))
        rig.state.screen.setState(.mouse)
        XCTAssertEqual(rig.facts.phoneSurface(on: pad), .mouse)
        rig.state.screen.setState(.gamepad)
        XCTAssertNil(rig.facts.phoneSurface(on: pad))

        rig.state.screen.setState(.mouse)
        rig.state.pointerConnectionId.setState("den")
        XCTAssertNil(rig.facts.phoneSurface(on: pad), "a session pointer goes to the PC, not through a pad")
    }

    func testTheOnScreenPadCarriesMotionOnlyWhenTheDeviceHasASensorAndThePadItPlaysHasMotion() throws {
        let with = try makeRig(motionSensor: true)
        XCTAssertTrue(with.facts.onScreenCapabilities.hasMotion)
        XCTAssertEqual(with.facts.onScreenFact.first?.features.map(\.feature), [.motion, .rumble])
        XCTAssertEqual(with.facts.playMotion, .padHasNone, "an Xbox pad has no motion to send")
        with.pads.types.setType(.dualSense, for: onScreenSlotId)
        XCTAssertEqual(with.facts.playMotion, .available)

        let without = try makeRig(motionSensor: false)
        without.pads.types.setType(.dualSense, for: onScreenSlotId)
        XCTAssertFalse(without.facts.onScreenCapabilities.hasMotion)
        XCTAssertEqual(without.facts.onScreenFact.first?.features.map(\.feature), [.rumble])
        XCTAssertEqual(without.facts.playMotion, .phoneHasNone)
    }

    func testTheOnScreenPadIsARowWithItsTypeItsDestinationAndItsMotion() throws {
        let rig = try makeRig()
        rig.pads.types.setType(.dualShock4, for: onScreenSlotId)
        rig.facts.readDestination = { DestinationFact(id: "den", name: $0, health: .online) }
        rig.facts.readMotionFact = { _ in MotionFact(carries: true, status: nil) }

        let row = try XCTUnwrap(rig.facts.onScreenFact.first)

        XCTAssertEqual(row.id, onScreenSlotId)
        XCTAssertEqual(row.link, .onScreen)
        XCTAssertEqual(row.emulateAs, .dualShock4)
        XCTAssertEqual(row.destination?.name, onScreenSlotId)
        XCTAssertEqual(row.motion, MotionFact(carries: true, status: nil))
        XCTAssertEqual(rig.facts.onScreenEmulateAs, .dualShock4)
    }

    func testTheSkinFollowsThePadItPlaysUnlessOneWasPicked() throws {
        let rig = try makeRig()
        rig.pads.types.setType(.dualSense, for: onScreenSlotId)
        XCTAssertEqual(rig.facts.onScreenPadPreferences.skin, PadSkin(emulatedPad: .dualSense))

        rig.arrange.setSkin(.switchPro)

        XCTAssertEqual(rig.facts.onScreenPadPreferences.skin, .switchPro)
        XCTAssertEqual(
            rig.facts.onScreenPadPreferences.landscapeArrangement,
            rig.arrange.arrangement(skin: .switchPro, orientation: .landscape)
        )
    }

    func testAPadLendsNoScreenUntilItsPCIsThere() throws {
        let rig = try makeRig()
        let pad = SatelliteModelFixture.pad

        XCTAssertEqual(rig.facts.phoneSurfaces(slotId: pad.id, capabilities: pad.capabilities), [], "an unbound pad lends nothing")
    }
}
