// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

final class BindingEditorMappersTests: XCTestCase {

    private var samplePc: ConnectionFact {
        ConnectionFact(
            id: "lr",
            name: "Living Room PC",
            address: "192.168.1.24",
            kind: .satellite,
            state: .online(latencyMs: 4, controllers: 1),
            protocolVersion: 5,
            features: SatelliteFeaturesFact(motion: true, rumble: true)
        )
    }

    private var samplePad: ControllerFact {
        ControllerFact(
            id: "ds",
            name: "DualSense",
            link: .usbC,
            batteryPercent: 80,
            destination: DestinationFact(id: "lr", name: "Living Room PC", health: .online),
            family: .dualSense,
            emulateAs: .dualSense,
            features: [
                ControllerFeatureFact(feature: .motion, enabled: true),
                ControllerFeatureFact(feature: .rumble, enabled: true),
                ControllerFeatureFact(feature: .touchpad, enabled: true)
            ]
        )
    }

    func testDirtyTrackingAndRememberedEmulationHint() {
        let clean = bindingEditorPageState(
            controllers: [samplePad],
            paired: [samplePc],
            id: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualSense,
            rememberedEmulateAs: .dualSense
        )
        XCTAssertFalse(clean.hasChanges)
        XCTAssertEqual(clean.rememberedHint, "Last used on Living Room PC")
        XCTAssertTrue(clean.canApply)

        let dirty = bindingEditorPageState(
            controllers: [samplePad],
            paired: [samplePc],
            id: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualSenseEdge,
            rememberedEmulateAs: .dualSense
        )
        XCTAssertTrue(dirty.hasChanges)
        XCTAssertNil(dirty.rememberedHint)
        XCTAssertEqual(dirty.discardDialog.title, "Discard binding changes?")
        XCTAssertEqual(dirty.capabilities.first { $0.feature == .extendedButtons }?.statusText, "Active")
        XCTAssertFalse(dirty.capabilities.contains { $0.feature == .mic || $0.feature == .speaker })
    }

    func testApplyOverlayAndPersistentErrorBanner() {
        let pad = ControllerFact(id: "ds", name: "DualSense", link: .usbC, batteryPercent: 80, destination: nil)
        let running = bindingEditorPageState(
            controllers: [pad],
            paired: [],
            apply: ApplyFact(slotId: "ds", connectionId: "lr", progress: .running(.applyingOnHost)),
            id: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualSense
        )
        XCTAssertTrue(running.applying)
        XCTAssertFalse(running.canApply)

        let failed = bindingEditorPageState(
            controllers: [pad],
            paired: [],
            apply: ApplyFact(slotId: "ds", connectionId: "lr", progress: .failed(.rejected)),
            id: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualSense
        )
        XCTAssertFalse(failed.applying)
        XCTAssertEqual(failed.errorBanner, "The PC refused the controller.")
    }
}
