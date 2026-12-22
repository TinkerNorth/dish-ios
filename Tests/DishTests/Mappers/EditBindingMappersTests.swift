// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

/// Verifies the dedicated Draft + Apply `EditBindingPage` mapper (D-88, D-5, D-66, D-70, D-71, N-14):
/// controller summary + `Controller settings`, live play actions, Destination picker with blockers,
/// Emulate as (`Last used on <PC>` + Moonlight protocol), What reaches your game (`F1`–`F3`),
/// and pinned Draft footer (`Cancel`/`Discard`, `Unbind`, `Bind`/`Apply`) with `N-14` guard.
final class EditBindingMappersTests: XCTestCase {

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

    func testUnboundControllerShowsDestinationsBlockersCustomConnectionFallbackAndBindFooter() {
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
        let state = editBindingPageState(controllers: [samplePad], paired: [living, full, needsPair], controllerId: "ds")
        XCTAssertEqual(state.title, "Edit binding")
        XCTAssertEqual(state.subtitle, "DualSense")
        guard case let .draft(draft) = state.content else { return XCTFail("draft state") }
        XCTAssertEqual(draft.controllerSettingsTitle, "Controller settings")
        XCTAssertEqual(draft.manageConnectionsTitle, "Manage connections")
        XCTAssertNil(draft.customConnectionTitle)
        XCTAssertEqual(draft.destinations.map(\.slotsText), ["3 of 16", "4 of 4", "0 of 16"])
        XCTAssertEqual(draft.destinations.map(\.selectable), [true, false, false])
        XCTAssertEqual(draft.destinations.map(\.blocker), [nil, "No free slots", "Pair this PC before binding."])
        XCTAssertNil(draft.footer.unbindTitle)
        XCTAssertEqual(draft.footer.applyTitle, "Bind")

        let noPcs = editBindingPageState(controllers: [samplePad], paired: [], controllerId: "ds")
        guard case let .draft(alone) = noPcs.content else { return XCTFail("draft state") }
        XCTAssertEqual(alone.customConnectionTitle, "Custom connection")
        XCTAssertEqual(alone.bindingHint, "Pair a PC on the Connections tab to bind this controller.")
        XCTAssertEqual(alone.footer.canApply, false)
    }

    func testSmartPreSelectionShowsD5BadgeWithoutArmingLeaveGuard() {
        let state = editBindingPageState(
            controllers: [samplePad],
            paired: [samplePc],
            controllerId: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualShock4,
            hasDraftOverride: true,
            userEditedDraft: false,
            rememberedEmulations: ["lr": .dualShock4]
        )
        guard case let .draft(preselected) = state.content else { return XCTFail("draft state") }
        XCTAssertFalse(state.shouldGuardLeave, "smart pre-selection must not arm N-14 on immediate Back")
        XCTAssertEqual(preselected.footer.discardTitle, "Cancel")
        XCTAssertEqual(preselected.footer.applyTitle, "Bind")
        XCTAssertEqual(preselected.footer.canApply, true)
        let ds4 = preselected.emulate.selectableOptions.first { $0.pad == .dualShock4 }
        XCTAssertEqual(ds4?.lastUsedBadge, "Last used on Living Room PC")
        XCTAssertNil(preselected.emulate.selectableOptions.first { $0.pad == .dualSense }?.lastUsedBadge)
    }

    func testDirtyDraftArmsLeaveGuardUpdatesCapabilitiesAndShowsDiscardUnbindApply() {
        let boundPad = ControllerFact(
            id: "ds",
            name: "DualSense",
            link: .usbC,
            batteryPercent: 84,
            destination: DestinationFact(id: "lr", name: "Living Room PC", health: .online),
            family: .dualSense,
            emulateAs: .dualSense,
            features: SlotSwitch.allCases.map { ControllerFeatureFact(feature: $0, enabled: true) }
        )
        let cleanState = editBindingPageState(
            controllers: [boundPad],
            paired: [samplePc],
            controllerId: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualSense,
            hasDraftOverride: true,
            userEditedDraft: false
        )
        guard case let .draft(clean) = cleanState.content else { return XCTFail("draft state") }
        XCTAssertFalse(cleanState.shouldGuardLeave)
        XCTAssertEqual(clean.footer.discardTitle, "Cancel")
        XCTAssertEqual(clean.footer.unbindTitle, "Unbind")
        XCTAssertEqual(clean.footer.applyTitle, "Apply")
        XCTAssertFalse(clean.footer.canApply, "clean bound draft disables Apply until edited")

        let dirtyState = editBindingPageState(
            controllers: [boundPad],
            paired: [samplePc],
            controllerId: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualSenseEdge,
            hasDraftOverride: true,
            userEditedDraft: true
        )
        guard case let .draft(dirty) = dirtyState.content else { return XCTFail("draft state") }
        XCTAssertTrue(dirtyState.shouldGuardLeave)
        XCTAssertEqual(dirty.footer.discardTitle, "Discard")
        XCTAssertEqual(dirty.footer.unbindTitle, "Unbind")
        XCTAssertEqual(dirty.footer.applyTitle, "Apply")
        XCTAssertTrue(dirty.footer.canApply)
        XCTAssertEqual(dirty.capabilities.first { $0.feature == .extendedButtons }?.statusText, "Active")
        XCTAssertFalse(dirty.capabilities.contains { $0.feature == .mic || $0.feature == .speaker })
    }

    func testLivePlayActionsOfferOpenGamepadAndOpenTouchpadWhenStreaming() {
        let onScreen = ControllerFact(
            id: onScreenSlotId,
            name: "",
            link: .onScreen,
            batteryPercent: nil,
            destination: DestinationFact(id: "lr", name: "Living Room PC", health: .online)
        )
        let state = editBindingPageState(controllers: [onScreen], paired: [samplePc], controllerId: onScreenSlotId)
        guard case let .draft(draft) = state.content else { return XCTFail("draft state") }
        XCTAssertEqual(draft.live?.playActions.map(\.title), ["Open gamepad"])
        XCTAssertEqual(draft.live?.playActions.map(\.screen), [.gamepad])

        let lent = ControllerFact(
            id: "xbox",
            name: "Xbox Wireless Controller",
            link: .bluetooth,
            batteryPercent: 70,
            destination: DestinationFact(id: "lr", name: "Living Room PC", health: .online),
            surfaces: [.touchpad]
        )
        let lentState = editBindingPageState(controllers: [lent], paired: [samplePc], controllerId: "xbox")
        guard case let .draft(lentDraft) = lentState.content else { return XCTFail("draft state") }
        XCTAssertEqual(lentDraft.live?.playActions.map(\.title), ["Open touchpad"])
    }

    func testMoonlightHostDraftShowsInlineHostAndCapabilities() {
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
        let mlState = editBindingPageState(
            controllers: [samplePad],
            paired: [host],
            moonlight: facts,
            controllerId: "ds",
            draftDestinationId: "ml-1",
            draftEmulateAs: .dualSense,
            draftHostEmulateType: Int(MoonlightControllerType.xbox),
            hasDraftOverride: true
        )
        guard case let .draft(ml) = mlState.content else { return XCTFail("draft state") }
        XCTAssertEqual(ml.destinations.first?.kindLabel, "Moonlight")
        XCTAssertEqual(ml.destinations.first?.slotsText, "1 of 4")
        XCTAssertEqual(ml.moonlightDestination?.app?.selection, "42")
        XCTAssertEqual(ml.emulate.hostSelectableOptions?.map(\.label), ["Auto", "Xbox", "PlayStation", "Nintendo"])
        XCTAssertEqual(ml.capabilities.first { $0.feature == .motion }?.statusText, "Unavailable")
    }

    func testApplyErrorBannerAndGoneState() {
        let failedState = editBindingPageState(
            controllers: [samplePad],
            paired: [samplePc],
            apply: ApplyFact(slotId: "ds", connectionId: "lr", progress: .failed(.rejected)),
            controllerId: "ds",
            draftDestinationId: "lr",
            draftEmulateAs: .dualSense,
            hasDraftOverride: true
        )
        guard case let .draft(failed) = failedState.content else { return XCTFail("draft state") }
        XCTAssertEqual(failed.errorBanner, "The PC refused the controller.")
        XCTAssertEqual(failed.failedConnectionId, "lr")
        XCTAssertEqual(failed.tryAgainTitle, "Try again")

        let gone = editBindingPageState(controllers: [], controllerId: "missing")
        XCTAssertEqual(gone.content, .gone(message: "This controller isn’t connected to your iPhone."))
    }

    func testFullMoonlightHostShowsNoFreeSlotsBlockerForUnboundController() {
        let fullMoonlight = ConnectionFact(
            id: "ml-full",
            name: "Apollo PC",
            address: "192.168.1.90",
            kind: .moonlight,
            state: .online(latencyMs: 6, controllers: 4),
            boundControllerIds: ["p1", "p2", "p3", "p4"]
        )
        let state = editBindingPageState(controllers: [samplePad], paired: [fullMoonlight], controllerId: "ds")
        guard case let .draft(draft) = state.content else { return XCTFail("draft state") }
        XCTAssertEqual(draft.destinations.first?.blocker, "No free slots")
        XCTAssertEqual(draft.destinations.first?.selectable, false)
    }

    func testRetryNeverAppliesADifferentDraftOrACancelledChange() {
        let previous = ApplyFact(slotId: "ds", connectionId: "office", progress: .failed(.rejected))
        let cancelled = ApplyFact(slotId: "ds", connectionId: samplePc.id, progress: .failed(.cancelled))
        for apply in [previous, cancelled] {
            let state = editBindingPageState(
                controllers: [samplePad],
                paired: [samplePc],
                apply: apply,
                controllerId: "ds",
                draftDestinationId: samplePc.id,
                hasDraftOverride: true
            )
            guard case let .draft(draft) = state.content else { return XCTFail("draft state") }
            XCTAssertNil(draft.failedConnectionId)
            XCTAssertNil(draft.errorBanner)
            XCTAssertTrue(draft.footer.canApply)
        }
    }

    @MainActor
    func testContainsEditBindingPreservesDirtyStateWhileControllerSettingsIsPushedAbove() throws {
        let suite = "com.tinkernorth.dish.ios.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let onboarding = OnboardingPreferenceStore(defaults: defaults)
        onboarding.markWelcomeComplete()
        let store = NavigationStore(onboarding: onboarding, startSetup: { _ in }, endSetup: {})

        store.send(.push(.editBinding(controllerId: "ds", preselectedPcId: nil)))
        store.setBindingDirty("ds", isDirty: true)
        XCTAssertTrue(store.containsEditBinding(controllerId: "ds"))

        store.send(.push(.controller(id: "ds")))
        XCTAssertTrue(store.containsEditBinding(controllerId: "ds"))
        XCTAssertEqual(store.dirtyControllerId, "ds")

        store.send(.pop)
        XCTAssertTrue(store.containsEditBinding(controllerId: "ds"))
        XCTAssertEqual(store.dirtyControllerId, "ds")

        store.send(.pop)
        XCTAssertEqual(store.pendingNavigation, .pop, "N-14 guard still active after returning from Controller settings")
        store.confirmDiscardAndProceed()
        XCTAssertFalse(store.containsEditBinding(controllerId: "ds"))
        XCTAssertNil(store.dirtyControllerId)
    }
}
