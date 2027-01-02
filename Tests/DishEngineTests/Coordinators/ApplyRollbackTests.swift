// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Narrow-fake suite for `ApplyRollback`: captures binding, picked emulation,
/// per-PC remembered emulation and Moonlight host type, and restores each on
/// cancel (whether the pad is still attached or has left).
@MainActor
final class ApplyRollbackTests: XCTestCase {

    private func makeRig() throws -> (pads: ControllerStack, network: NetworkStack) {
        let defaults = try TestDefaults.fresh(self)
        let pads = ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad]), defaults: defaults)
        let network = TestNetwork.stack(defaults: defaults)
        return (pads, network)
    }

    func testCaptureAndRestorePutsBackPriorSatelliteBindingAndPreferences() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den").id
        let office = rig.network.poolSatellite("office").id
        let slot = SatelliteModelFixture.pad.id

        rig.pads.types.setType(.dualSense, for: slot)
        rig.pads.perPcEmulation.remember(.switchPro, slotId: slot, connectionId: office)
        XCTAssertTrue(rig.network.hub.bind(slotId: slot, connectionId: den, capabilities: .none, emulateAs: .dualSense))

        let rollback = ApplyRollback.capture(slotId: slot, targetConnectionId: office, pads: rig.pads, hub: rig.network.hub)
        XCTAssertEqual(rollback.priorConnectionId, den)
        XCTAssertEqual(rollback.priorPickedType, .dualSense)
        XCTAssertEqual(rollback.priorTargetRememberedEmulation, .switchPro)
        XCTAssertNil(rollback.priorMoonlightType)

        rig.pads.types.setType(.xboxWireless, for: slot)
        rig.pads.perPcEmulation.remember(.xboxWireless, slotId: slot, connectionId: office)
        _ = rig.network.hub.bind(slotId: slot, connectionId: office, capabilities: .none, emulateAs: .xboxWireless)

        rollback.restore(
            pads: rig.pads,
            hub: rig.network.hub,
            pad: BindablePad(capabilities: .none, family: .dualSense)
        )
        XCTAssertEqual(rig.network.hub.bindings[slot], den)
        XCTAssertEqual(rig.pads.types.typeFor(slot), .dualSense)
        XCTAssertEqual(rig.pads.perPcEmulation.remembered(slotId: slot, connectionId: office), .switchPro)
    }

    func testRestoreClearsBindingAndPreferencesWhenPriorWasUnbound() throws {
        let rig = try makeRig()
        let office = rig.network.poolSatellite("office").id
        let slot = SatelliteModelFixture.pad.id

        let rollback = ApplyRollback.capture(slotId: slot, targetConnectionId: office, pads: rig.pads, hub: rig.network.hub)
        XCTAssertNil(rollback.priorConnectionId)

        rig.pads.types.setType(.xboxWireless, for: slot)
        rig.pads.perPcEmulation.remember(.xboxWireless, slotId: slot, connectionId: office)
        _ = rig.network.hub.bind(slotId: slot, connectionId: office, capabilities: .none, emulateAs: .xboxWireless)

        rollback.restore(pads: rig.pads, hub: rig.network.hub, pad: nil)
        XCTAssertNil(rig.network.hub.bindings[slot])
        XCTAssertNil(rig.pads.types.typeFor(slot))
        XCTAssertNil(rig.pads.perPcEmulation.remembered(slotId: slot, connectionId: office))
    }
}
