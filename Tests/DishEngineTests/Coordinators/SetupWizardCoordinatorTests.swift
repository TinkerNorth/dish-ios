// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import XCTest
@testable import DishEngine

/// The setup intents through `AppContainer`: each applies the machine to the
/// container's walk and runs what it asks for.
@MainActor
final class SetupWizardCoordinatorTests: XCTestCase {

    private let pad = InputKind.detectedPad(id: "pad-1", family: .dualSense)
    private let den = DestinationPick.satellite(id: "mid:den")

    private func makeContainer(_ access: AnsweredLocalNetworkAccess) throws -> AppContainer {
        let defaults = try TestDefaults.fresh(self)
        let source = FakeControllerSource(slots: [ControllerSlot(id: "pad-1", name: "DualSense", family: .dualSense)])
        return AppContainer(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            streamSettings: StreamSettingsStores(defaults: defaults),
            padArrange: PadArrangeStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: access,
            pads: ControllerStack(source: source, defaults: defaults),
            network: TestNetwork.stack(defaults: defaults, remembered: [TestNetwork.satellite("den")]),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults)
        )
    }

    private func freshContainer() throws -> AppContainer {
        try makeIsolatedContainer(defaults: TestDefaults.fresh(self))
    }

    func testAFreshModelHasNoWalk() throws {
        XCTAssertNil(try freshContainer().controllersStore.setup)
    }

    func testStartingSetupOpensAWalkAtItsStart() throws {
        let container = try freshContainer()
        container.controllersStore.startSetup(.welcome)
        XCTAssertEqual(container.controllersStore.setup, SetupState(start: .welcome))
        container.controllersStore.startSetup(.input)
        XCTAssertEqual(container.controllersStore.setup, SetupState(start: .input), "a second start opens a fresh walk")
    }

    func testEndingSetupDropsTheWalk() throws {
        let container = try freshContainer()
        container.controllersStore.startSetup(.welcome)
        container.controllersStore.endSetup()
        XCTAssertNil(container.controllersStore.setup)
    }

    func testIntentsWithoutAWalkDoNothing() throws {
        let access = AnsweredLocalNetworkAccess(status: .unknown)
        let container = try makeContainer(access)
        container.controllersStore.setupNext()
        container.controllersStore.setupBack()
        container.controllersStore.setupSkip()
        container.controllersStore.pickSetupInput(.wired)
        container.controllersStore.answerLocalNetwork(allowed: true)
        container.controllersStore.pickSetupDestination(.byAddress)
        container.controllersStore.setSetupEmulateAs(.switchPro)
        container.controllersStore.setSetupMotion(true)
        container.controllersStore.bindSetup()
        XCTAssertNil(container.controllersStore.setup)
        XCTAssertEqual(access.asks + access.scans, 0)
        XCTAssertEqual(container.network.hub.bindings, [:])
    }

    func testNextAndBackWalkTheSteps() throws {
        let container = try freshContainer()
        container.controllersStore.startSetup(.welcome)
        container.controllersStore.setupNext()
        XCTAssertEqual(container.controllersStore.setup?.step, .input)
        container.controllersStore.setupBack()
        XCTAssertEqual(container.controllersStore.setup?.step, .welcome)
    }

    func testSkipKeepsTheWalkForTheNavigationToLower() throws {
        let container = try freshContainer()
        container.controllersStore.startSetup(.input)
        container.controllersStore.setupSkip()
        XCTAssertEqual(container.controllersStore.setup, SetupState(start: .input))
    }

    func testPickingAnInputReadsTheLocalNetworkStatus() throws {
        let unasked = try makeContainer(AnsweredLocalNetworkAccess(status: .unknown))
        unasked.controllersStore.startSetup(.input)
        unasked.controllersStore.pickSetupInput(pad)
        XCTAssertEqual(unasked.controllersStore.setup?.step, .localNetworkPrimer)

        let access = AnsweredLocalNetworkAccess(status: .allowed)
        let allowed = try makeContainer(access)
        allowed.controllersStore.startSetup(.input)
        allowed.controllersStore.pickSetupInput(pad)
        XCTAssertEqual(allowed.controllersStore.setup?.step, .pickPC)
        XCTAssertEqual(access.scans, 1, "the scan reached the seam")
    }

    func testThePrimersContinueAsksIOSAndTheAnswerScans() throws {
        let access = AnsweredLocalNetworkAccess(status: .unknown)
        let container = try makeContainer(access)
        container.controllersStore.startSetup(.input)
        container.controllersStore.pickSetupInput(pad)
        container.controllersStore.setupNext()
        XCTAssertEqual(access.asks, 1)
        access.status = .allowed
        container.controllersStore.answerLocalNetwork(allowed: true)
        XCTAssertEqual(container.controllersStore.setup?.step, .pickPC)
        XCTAssertEqual(access.scans, 1)
    }

    func testThePrimerBeingAnsweredMarksItSeenSoTheConnectionsTabMayScan() throws {
        let container = try makeContainer(AnsweredLocalNetworkAccess(status: .unknown))
        XCTAssertFalse(container.onboarding.state.localNetworkPrimed)
        container.controllersStore.startSetup(.input)
        container.controllersStore.pickSetupInput(pad)
        XCTAssertFalse(container.onboarding.state.localNetworkPrimed, "reading the primer is not asking")
        container.controllersStore.setupNext()
        XCTAssertTrue(container.onboarding.state.localNetworkPrimed)
    }

    func testAGuideWalkedAfterIOSWasAskedMarksTheQuestionExplainedToo() throws {
        let container = try makeContainer(AnsweredLocalNetworkAccess(status: .allowed))
        container.controllersStore.startSetup(.welcome)
        container.controllersStore.setupNext()
        container.controllersStore.pickSetupInput(pad)
        XCTAssertEqual(container.controllersStore.setup?.step, .pickPC)
        XCTAssertTrue(container.onboarding.state.localNetworkPrimed)
    }

    func testPickingAPCAndEditingTheDraftReachReview() throws {
        let container = try makeContainer(AnsweredLocalNetworkAccess(status: .allowed))
        container.controllersStore.startSetup(.input)
        container.controllersStore.pickSetupInput(pad)
        container.controllersStore.pickSetupDestination(den)
        container.controllersStore.setSetupEmulateAs(.switchPro)
        container.controllersStore.setSetupMotion(false)
        XCTAssertEqual(container.controllersStore.setup?.step, .review)
        XCTAssertEqual(
            container.controllersStore.setup?.draft,
            SetupDraft(input: pad, destination: den, emulateAs: .switchPro, motion: false)
        )
    }

    func testBindBindsTheDetectedPadToThePickedSatelliteWithTheWalksChoices() throws {
        let container = try makeContainer(AnsweredLocalNetworkAccess(status: .allowed))
        container.controllersStore.startSetup(.input)
        container.controllersStore.pickSetupInput(pad)
        container.controllersStore.pickSetupDestination(den)
        container.controllersStore.setSetupEmulateAs(.switchPro)
        container.controllersStore.setSetupMotion(false)
        container.controllersStore.bindSetup()
        XCTAssertEqual(container.network.hub.bindings, ["pad-1": "mid:den"])
        XCTAssertEqual(container.pads.types.typeFor("pad-1"), .switchPro)
        XCTAssertFalse(container.pads.switches.preferences(for: "pad-1").isOn(.motion))
        XCTAssertEqual(container.bindingProgress, .running(.binding), "no session yet, so the bind waits for the link")
        XCTAssertEqual(container.network.wifi.get("mid:den")?.state, .linking, "the satellite is reached for")
    }

    func testBindOfTheOnScreenGamepadBindsItsSlotToThePickedSatellite() throws {
        let container = try makeContainer(AnsweredLocalNetworkAccess(status: .allowed))
        container.controllersStore.startSetup(.input)
        container.controllersStore.pickSetupInput(.onScreen)
        container.controllersStore.pickSetupDestination(den)
        container.controllersStore.setSetupEmulateAs(.dualSense)
        container.controllersStore.bindSetup()
        XCTAssertEqual(container.network.hub.bindings, [onScreenSlotId: "mid:den"])
        XCTAssertEqual(container.shellFacts.controllers.map(\.id), ["pad-1", onScreenSlotId], "the on-screen gamepad joins the controllers")
        XCTAssertEqual(container.pads.types.typeFor(onScreenSlotId), .dualSense)
        XCTAssertEqual(container.bindingProgress, .running(.binding))
    }

    func testBindWithoutAPadOrAPCBindsNothing() throws {
        let noPad = try makeContainer(AnsweredLocalNetworkAccess(status: .allowed))
        noPad.controllersStore.startSetup(.input)
        noPad.controllersStore.pickSetupInput(.wired)
        noPad.controllersStore.pickSetupDestination(den)
        noPad.controllersStore.bindSetup()
        XCTAssertEqual(noPad.network.hub.bindings, [:])

        let noAddress = try makeContainer(AnsweredLocalNetworkAccess(status: .allowed))
        noAddress.controllersStore.startSetup(.input)
        noAddress.controllersStore.pickSetupInput(.onScreen)
        noAddress.controllersStore.pickSetupDestination(.byAddress)
        noAddress.controllersStore.bindSetup()
        XCTAssertEqual(noAddress.network.hub.bindings, [:])
        XCTAssertEqual(noAddress.bindingProgress, .idle)
    }

    func testSelectingBluetoothWaitsForAttachedBluetoothControllerAndBindsWhenItArrives() async throws {
        let defaults = try TestDefaults.fresh(self)
        let source = FakeControllerSource(slots: [])
        let container = AppContainer(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            streamSettings: StreamSettingsStores(defaults: defaults),
            padArrange: PadArrangeStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: AnsweredLocalNetworkAccess(status: .allowed),
            pads: ControllerStack(source: source, defaults: defaults),
            network: TestNetwork.stack(defaults: defaults, remembered: [TestNetwork.satellite("den")]),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults)
        )
        container.controllersStore.startSetup(.input)
        container.controllersStore.pickSetupInput(.bluetooth)
        XCTAssertEqual(
            container.controllersStore.setup?.step,
            .bluetoothPairing,
            "selecting Bluetooth controller stops on guidance step instead of binding nil"
        )
        XCTAssertEqual(container.controllersStore.setup?.canGoBack, true)

        source.slots = [ControllerSlot(id: "bt-1", name: "DualSense", link: .bluetooth, family: .dualSense)]
        let advanced = await waitUntil { container.controllersStore.setup?.step != .bluetoothPairing }
        XCTAssertTrue(advanced)
        XCTAssertEqual(
            container.controllersStore.setup?.step,
            .pickPC,
            "attaching a Bluetooth GCController advances cleanly to Destination"
        )
        XCTAssertEqual(container.controllersStore.setup?.draft.input, .detectedPad(id: "bt-1", family: .dualSense))

        container.controllersStore.pickSetupDestination(den)
        XCTAssertEqual(container.controllersStore.setup?.step, .review)
        container.controllersStore.bindSetup()
        XCTAssertEqual(container.network.hub.bindings, ["bt-1": "mid:den"])
    }

    func testSelectingBluetoothWithExistingBluetoothPadStaysOnStepUntilPickedOrNewPadConnects() async throws {
        let defaults = try TestDefaults.fresh(self)
        let existing = ControllerSlot(id: "bt-existing", name: "Xbox Wireless", link: .bluetooth, family: .xbox)
        let source = FakeControllerSource(slots: [existing])
        let container = AppContainer(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            streamSettings: StreamSettingsStores(defaults: defaults),
            padArrange: PadArrangeStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: AnsweredLocalNetworkAccess(status: .allowed),
            pads: ControllerStack(source: source, defaults: defaults),
            network: TestNetwork.stack(defaults: defaults, remembered: [TestNetwork.satellite("den")]),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults)
        )
        container.controllersStore.startSetup(.input)
        container.controllersStore.pickSetupInput(.bluetooth)
        XCTAssertEqual(container.controllersStore.setup?.step, .bluetoothPairing)

        source.slots = [existing, ControllerSlot(id: "bt-new", name: "DualSense", link: .bluetooth, family: .dualSense)]
        let advanced = await waitUntil { container.controllersStore.setup?.step != .bluetoothPairing }
        XCTAssertTrue(advanced)
        XCTAssertEqual(container.controllersStore.setup?.step, .pickPC)
        XCTAssertEqual(container.controllersStore.setup?.draft.input, .detectedPad(id: "bt-new", family: .dualSense))
    }

    func testDirectCoordinatorDestinationAndBluetoothHelpersWorkCleanly() throws {
        let container = try makeContainer(AnsweredLocalNetworkAccess(status: .allowed))
        let setup = container.coordinators.setup
        XCTAssertNil(setup.setupSource.state)
        XCTAssertFalse(setup.isOnDestinationStep)

        setup.startSetup(.input)
        setup.pickSetupInput(pad)
        XCTAssertTrue(setup.isOnDestinationStep)
        setup.advanceFromCustomConnection(id: "mid:den", kind: .satellite)
        XCTAssertEqual(setup.setup?.step, .review)
        setup.checkBluetoothControllerAttached()
    }
}
