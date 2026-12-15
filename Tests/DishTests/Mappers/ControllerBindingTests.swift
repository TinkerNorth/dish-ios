// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

/// Verifies unified single-page binding state in `ControllerMappers`:
/// destination cards + slot/pairing blockers, smart pre-selection without premature N-14 guard,
/// D-5 `"Last used on <PC>"` badges, inline Moonlight controls, ApplyOverlay/ErrorBanner, and global `Off in Settings`.
final class ControllerBindingTests: XCTestCase {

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
            batteryPercent: 84,
            destination: nil,
            family: .dualSense,
            emulateAs: .dualSense,
            features: SlotSwitch.allCases.map { ControllerFeatureFact(feature: $0, enabled: true) }
        )
    }

    func testAnUnboundPadShowsPairedPCsWithBlockersAndAddPC() {
        let living = ConnectionFact(
            id: "lr",
            name: "Living Room PC",
            address: "192.168.1.24",
            kind: .satellite,
            state: .online(latencyMs: 4, controllers: 1),
            boundControllerIds: ["p1"],
            satelliteVersion: "2.5",
            maxControllers: 16,
            otherSlots: 2
        )
        let full = ConnectionFact(
            id: "full",
            name: "Full PC",
            address: "192.168.1.25",
            kind: .satellite,
            state: .online(latencyMs: 5, controllers: 4),
            boundControllerIds: ["p1", "p2"],
            maxControllers: 4,
            otherSlots: 2
        )
        let needsPair = ConnectionFact(id: "np", name: "Needs Pair PC", address: "192.168.1.26", kind: .satellite, state: .needsPairing)
        let state = controllerPageState(controllers: [samplePad], paired: [living, full, needsPair], id: "ds")
        guard case let .pad(page) = state.content else { return XCTFail("pad state") }
        XCTAssertNil(page.unbind)
        XCTAssertEqual(page.manageConnectionsTitle, "Manage connections")
        XCTAssertNil(page.customConnectionTitle, "Custom connection secondary button only shown when no paired destinations exist")
        XCTAssertEqual(page.destinations.map(\.slotsText), ["3 of 16", "4 of 4", "0 of 16"])
        XCTAssertEqual(page.destinations.map(\.selectable), [true, false, false])
        XCTAssertEqual(page.destinations.map(\.blocker), [nil, "No free slots", "Pair this PC before binding."])
        XCTAssertEqual(page.destinations.first?.kindLabel, "Satellite 2.5")

        let aloneState = controllerPageState(controllers: [samplePad], paired: [], id: "ds")
        guard case let .pad(alone) = aloneState.content else { return XCTFail("pad state") }
        XCTAssertEqual(alone.manageConnectionsTitle, "Manage connections")
        XCTAssertEqual(alone.customConnectionTitle, "Custom connection")
        XCTAssertEqual(alone.bindingHint, "Pair a PC on the Connections tab to bind this controller.")
        XCTAssertEqual(alone.footer?.applyTitle, "Bind")
        XCTAssertEqual(alone.footer?.canApply, false)
    }

    func testSmartPreSelectionShowsD5BadgeWithoutArmingLeaveGuard() {
        let statePreselected = controllerPageState(
            controllers: [samplePad],
            paired: [samplePc],
            id: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualShock4,
            hasDraftOverride: true,
            userEditedDraft: false,
            rememberedEmulations: ["lr": .dualShock4]
        )
        guard case let .pad(preselected) = statePreselected.content else { return XCTFail("pad state") }
        XCTAssertFalse(statePreselected.shouldGuardLeave, "smart pre-selection must not arm N-14 on immediate Back")
        XCTAssertNil(preselected.footer?.discardTitle)
        XCTAssertEqual(preselected.footer?.applyTitle, "Bind")
        XCTAssertEqual(preselected.footer?.canApply, true)
        let ds4 = preselected.emulate.selectableOptions.first { $0.pad == .dualShock4 }
        XCTAssertEqual(ds4?.lastUsedBadge, "Last used on Living Room PC")
        XCTAssertNil(preselected.emulate.selectableOptions.first { $0.pad == .dualSense }?.lastUsedBadge)
    }

    func testDirtyDraftArmsLeaveGuardAndUpdatesWhatReachesYourGame() {
        let editedState = controllerPageState(
            controllers: [samplePad],
            paired: [samplePc],
            id: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualSenseEdge,
            hasDraftOverride: true,
            userEditedDraft: true,
            rememberedEmulations: ["lr": .dualShock4]
        )
        guard case let .pad(edited) = editedState.content else { return XCTFail("pad state") }
        XCTAssertTrue(editedState.shouldGuardLeave)
        XCTAssertEqual(edited.footer?.discardTitle, "Discard")
        XCTAssertEqual(edited.capabilitiesTitle, "What reaches your game")
        XCTAssertEqual(edited.capabilities.first { $0.feature == .extendedButtons }?.statusText, "Active")
        XCTAssertFalse(edited.capabilities.contains { $0.feature == .mic || $0.feature == .speaker })
        XCTAssertEqual(edited.discardDialog.title, "Discard binding changes?")

        let boundPad = ControllerFact(
            id: "ds",
            name: "DualSense",
            link: .usbC,
            batteryPercent: 84,
            destination: DestinationFact(id: "lr", name: "Living Room PC", health: .online),
            family: .dualSense,
            emulateAs: .dualSense
        )
        let boundDirtyState = controllerPageState(
            controllers: [boundPad],
            paired: [samplePc],
            id: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .xboxWireless,
            hasDraftOverride: true,
            userEditedDraft: true
        )
        guard case let .pad(boundDirty) = boundDirtyState.content else { return XCTFail("pad state") }
        XCTAssertTrue(boundDirty.hasChanges)
        XCTAssertTrue(boundDirtyState.shouldGuardLeave)
        XCTAssertEqual(boundDirty.footer?.applyTitle, "Apply")
        XCTAssertEqual(boundDirty.footer?.discardTitle, "Discard")
    }

    func testDraftApplyOverlayAndPersistentErrorBanner() {
        let runningState = controllerPageState(
            controllers: [samplePad],
            paired: [samplePc],
            apply: ApplyFact(slotId: "ds", connectionId: "lr", progress: .running(.applyingOnHost)),
            id: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualSense,
            hasDraftOverride: true
        )
        guard case let .pad(running) = runningState.content else { return XCTFail("pad state") }
        XCTAssertTrue(running.applying)
        XCTAssertEqual(running.footer?.canApply, false)

        let failedState = controllerPageState(
            controllers: [samplePad],
            paired: [samplePc],
            apply: ApplyFact(slotId: "ds", connectionId: "lr", progress: .failed(.rejected)),
            id: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualSense,
            hasDraftOverride: true
        )
        guard case let .pad(failed) = failedState.content else { return XCTFail("pad state") }
        XCTAssertFalse(failed.applying)
        XCTAssertEqual(failed.errorBanner, "The PC refused the controller.")
        XCTAssertEqual(failed.tryAgainTitle, "Try again")
        XCTAssertEqual(failed.failedConnectionId, "lr")
    }

    private func sampleMoonlightHostAndFacts() -> (ConnectionFact, MoonlightFacts) {
        let host = ConnectionFact(
            id: "ml-1",
            name: "Bedroom PC",
            address: "192.168.1.90",
            kind: .moonlight,
            state: .online(latencyMs: 6, controllers: 1),
            boundControllerIds: ["other"]
        )
        let summary = ConnectionSummary(
            id: "ml-1",
            name: "Bedroom PC",
            address: "192.168.1.90",
            udpPort: nil,
            live: .connected,
            latencyMs: 6,
            compat: .unknown,
            kind: .moonlight,
            boundSlotIds: ["other"]
        )
        let facts = MoonlightFacts(
            hosts: [summary],
            phases: ["ml-1": .streaming],
            apps: ["ml-1": [MoonlightApp(id: "42", title: "Steam Big Picture", hdrSupported: false)]],
            pickedApps: ["ml-1": "42"]
        )
        return (host, facts)
    }

    func testMoonlightDraftShowsInlineHostControlsSelectableOptionsAndCapabilities() {
        let (host, mlFacts) = sampleMoonlightHostAndFacts()
        let state = controllerPageState(
            controllers: [samplePad],
            paired: [host],
            forwarding: ForwardingFlags(),
            moonlight: mlFacts,
            id: "ds",
            draftDestinationId: "ml-1",
            draftEmulateAs: .dualSense,
            draftHostEmulateType: Int(MoonlightControllerType.xbox),
            hasDraftOverride: true
        )
        guard case let .pad(page) = state.content else { return XCTFail("pad state") }
        XCTAssertEqual(page.destinations.first?.kindLabel, "Moonlight")
        XCTAssertEqual(page.destinations.first?.slotsText, "1 of 4")
        XCTAssertEqual(page.moonlightDestination?.app?.selection, "42")
        XCTAssertEqual(
            page.emulate.hostSelectableOptions?.map(\DraftMoonlightEmulateOption.label),
            ["Auto", "Xbox", "PlayStation", "Nintendo"]
        )
        XCTAssertEqual(page.emulate.hostSelectableOptions?.first { $0.id == Int(MoonlightControllerType.xbox) }?.selected, true)
        XCTAssertEqual(page.capabilities.first { $0.feature == CapFeature.motion }?.statusText, "Unavailable")
    }

    func testGlobalSettingsOffShowsOffInSettingsAndDisablesPerControllerFunction() throws {
        let forwarding = ForwardingFlags(motion: false, touchpad: true, rumble: false, lightbar: false)
        let state = controllerPageState(controllers: [samplePad], forwarding: forwarding, id: "ds")
        guard case let .pad(page) = state.content else { return XCTFail("pad state") }
        let motion = try XCTUnwrap(page.functions?.rows.first { $0.feature == SlotSwitch.motion })
        XCTAssertTrue(motion.disabledBySettings)
        XCTAssertFalse(motion.isOn)
        XCTAssertEqual(motion.status?.text, "Off in Settings")
        XCTAssertEqual(page.thisControllerTitle, "This controller")
        XCTAssertEqual(page.benchTitle, "Controller tests")

        let onScreen = ControllerFact(id: onScreenSlotId, name: "", link: .onScreen, batteryPercent: nil, destination: nil)
        guard case let .pad(onScreenPage) = controllerPageState(controllers: [onScreen], id: onScreenSlotId).content else {
            return XCTFail("on-screen pad state")
        }
        XCTAssertNil(onScreenPage.benchTitle)
    }

    func testLeafTelemetryHelperResolvesMatchingControllerWithoutDrivingRootPageState() {
        let reading = PadDiagnostics(controller: samplePad, rates: PadRates(reportHz: 250, motionHz: 120), reports: 30, wire: nil)
        let isolated = telemetryState(forId: "ds", controllers: [samplePad], readings: [reading])
        XCTAssertEqual(isolated?.rows.first?.value, "250 Hz")
        XCTAssertNil(telemetryState(forId: "missing", controllers: [samplePad], readings: [reading]))

        guard case let .pad(rootWithoutPads) = controllerPageState(controllers: [samplePad], id: "ds").content else {
            return XCTFail("pad state")
        }
        XCTAssertNil(rootWithoutPads.telemetry)
    }
}
