// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// A Local Network seam whose status a test sets.
@MainActor
private final class AnsweredLocalNetworkAccess: LocalNetworkAccess {
    var status: LocalNetworkStatus
    private(set) var asks = 0
    private(set) var scans = 0

    init(status: LocalNetworkStatus) {
        self.status = status
    }

    func ask() {
        asks += 1
    }

    func scan() {
        scans += 1
    }
}

/// The setup intents through the model: each applies the machine to the
/// model's walk and runs what it asks for.
@MainActor
final class AppModelSetupTests: XCTestCase {

    private let pad = InputKind.detectedPad(id: "pad-1", family: .dualSense)
    private let den = DestinationPick.satellite(id: "mid:den")

    private func model(_ access: AnsweredLocalNetworkAccess) throws -> AppModel {
        let defaults = try TestDefaults.fresh(self)
        let source = FakeControllerSource(slots: [ControllerSlot(id: "pad-1", name: "DualSense", family: .dualSense)])
        return AppModel(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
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

    private func freshModel() throws -> AppModel {
        try AppModel(defaults: TestDefaults.fresh(self))
    }

    func testAFreshModelHasNoWalk() throws {
        XCTAssertNil(try freshModel().setup)
    }

    func testStartingSetupOpensAWalkAtItsStart() throws {
        let model = try freshModel()
        model.startSetup(.welcome)
        XCTAssertEqual(model.setup, SetupState(start: .welcome))
        model.startSetup(.input)
        XCTAssertEqual(model.setup, SetupState(start: .input), "a second start opens a fresh walk")
    }

    func testEndingSetupDropsTheWalk() throws {
        let model = try freshModel()
        model.startSetup(.welcome)
        model.endSetup()
        XCTAssertNil(model.setup)
    }

    func testIntentsWithoutAWalkDoNothing() throws {
        let access = AnsweredLocalNetworkAccess(status: .unknown)
        let model = try model(access)
        model.setupNext()
        model.setupBack()
        model.setupSkip()
        model.pickSetupInput(.wired)
        model.answerLocalNetwork(allowed: true)
        model.pickSetupDestination(.byAddress)
        model.setSetupEmulateAs(.switchPro)
        model.setSetupMotion(true)
        model.bindSetup()
        XCTAssertNil(model.setup)
        XCTAssertEqual(access.asks + access.scans, 0)
        XCTAssertEqual(model.network.hub.bindings, [:])
    }

    func testNextAndBackWalkTheSteps() throws {
        let model = try freshModel()
        model.startSetup(.welcome)
        model.setupNext()
        XCTAssertEqual(model.setup?.step, .input)
        model.setupBack()
        XCTAssertEqual(model.setup?.step, .welcome)
    }

    func testSkipKeepsTheWalkForTheNavigationToLower() throws {
        let model = try freshModel()
        model.startSetup(.input)
        model.setupSkip()
        XCTAssertEqual(model.setup, SetupState(start: .input))
    }

    func testPickingAnInputReadsTheLocalNetworkStatus() throws {
        let unasked = try model(AnsweredLocalNetworkAccess(status: .unknown))
        unasked.startSetup(.input)
        unasked.pickSetupInput(pad)
        XCTAssertEqual(unasked.setup?.step, .localNetworkPrimer)

        let access = AnsweredLocalNetworkAccess(status: .allowed)
        let allowed = try model(access)
        allowed.startSetup(.input)
        allowed.pickSetupInput(pad)
        XCTAssertEqual(allowed.setup?.step, .pickPC)
        XCTAssertEqual(access.scans, 1, "the scan reached the seam")
    }

    func testThePrimersContinueAsksIOSAndTheAnswerScans() throws {
        let access = AnsweredLocalNetworkAccess(status: .unknown)
        let model = try model(access)
        model.startSetup(.input)
        model.pickSetupInput(pad)
        model.setupNext()
        XCTAssertEqual(access.asks, 1)
        access.status = .allowed
        model.answerLocalNetwork(allowed: true)
        XCTAssertEqual(model.setup?.step, .pickPC)
        XCTAssertEqual(access.scans, 1)
    }

    func testThePrimerBeingAnsweredMarksItSeenSoTheConnectionsTabMayScan() throws {
        let model = try model(AnsweredLocalNetworkAccess(status: .unknown))
        XCTAssertFalse(model.onboarding.state.localNetworkPrimed)
        model.startSetup(.input)
        model.pickSetupInput(pad)
        XCTAssertFalse(model.onboarding.state.localNetworkPrimed, "reading the primer is not asking")
        model.setupNext()
        XCTAssertTrue(model.onboarding.state.localNetworkPrimed)
    }

    /// Settings › Setup guide, with iOS asked already, walks past the
    /// primer straight to Pick your PC, whose scan is the question's answer.
    func testAGuideWalkedAfterIOSWasAskedMarksTheQuestionExplainedToo() throws {
        let model = try model(AnsweredLocalNetworkAccess(status: .allowed))
        model.startSetup(.welcome)
        model.setupNext()
        model.pickSetupInput(pad)
        XCTAssertEqual(model.setup?.step, .pickPC)
        XCTAssertTrue(model.onboarding.state.localNetworkPrimed)
    }

    func testPickingAPCAndEditingTheDraftReachReview() throws {
        let model = try model(AnsweredLocalNetworkAccess(status: .allowed))
        model.startSetup(.input)
        model.pickSetupInput(pad)
        model.pickSetupDestination(den)
        model.setSetupEmulateAs(.switchPro)
        model.setSetupMotion(false)
        XCTAssertEqual(model.setup?.step, .review)
        XCTAssertEqual(model.setup?.draft, SetupDraft(input: pad, destination: den, emulateAs: .switchPro, motion: false))
    }

    /// Review's Bind binds the pad it names to the satellite it picked,
    /// with the walk's pick and motion switch, and reaches for the satellite.
    func testBindBindsTheDetectedPadToThePickedSatelliteWithTheWalksChoices() throws {
        let model = try model(AnsweredLocalNetworkAccess(status: .allowed))
        model.startSetup(.input)
        model.pickSetupInput(pad)
        model.pickSetupDestination(den)
        model.setSetupEmulateAs(.switchPro)
        model.setSetupMotion(false)
        model.bindSetup()
        XCTAssertEqual(model.network.hub.bindings, ["pad-1": "mid:den"])
        XCTAssertEqual(model.pads.types.typeFor("pad-1"), .switchPro)
        XCTAssertFalse(model.pads.switches.preferences(for: "pad-1").isOn(.motion))
        XCTAssertEqual(model.bindingProgress, .running(.binding), "no session yet, so the bind waits for the link")
        XCTAssertEqual(model.network.wifi.get("mid:den")?.state, .linking, "the satellite is reached for")
    }

    /// Review's Bind of the on-screen gamepad lists it and binds its own
    /// slot to the satellite, with the pick the walk chose.
    func testBindOfTheOnScreenGamepadBindsItsSlotToThePickedSatellite() throws {
        let model = try model(AnsweredLocalNetworkAccess(status: .allowed))
        model.startSetup(.input)
        model.pickSetupInput(.onScreen)
        model.pickSetupDestination(den)
        model.setSetupEmulateAs(.dualSense)
        model.bindSetup()
        XCTAssertEqual(model.network.hub.bindings, [onScreenSlotId: "mid:den"])
        XCTAssertEqual(model.shellFacts.controllers.map(\.id), ["pad-1", onScreenSlotId], "the on-screen gamepad joins the controllers")
        XCTAssertEqual(model.pads.types.typeFor(onScreenSlotId), .dualSense)
        XCTAssertEqual(model.bindingProgress, .running(.binding))
    }

    /// A way in with no pad yet, or a walk without a destination, binds nothing.
    func testBindWithoutAPadOrAPCBindsNothing() throws {
        let noPad = try model(AnsweredLocalNetworkAccess(status: .allowed))
        noPad.startSetup(.input)
        noPad.pickSetupInput(.wired)
        noPad.pickSetupDestination(den)
        noPad.bindSetup()
        XCTAssertEqual(noPad.network.hub.bindings, [:])

        let noAddress = try model(AnsweredLocalNetworkAccess(status: .allowed))
        noAddress.startSetup(.input)
        noAddress.pickSetupInput(.onScreen)
        noAddress.pickSetupDestination(.byAddress)
        noAddress.bindSetup()
        XCTAssertEqual(noAddress.network.hub.bindings, [:])
        XCTAssertEqual(noAddress.bindingProgress, .idle)
    }

    func testSelectingBluetoothWaitsForAttachedBluetoothControllerAndBindsWhenItArrives() async throws {
        let defaults = try TestDefaults.fresh(self)
        let source = FakeControllerSource(slots: [])
        let model = AppModel(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: AnsweredLocalNetworkAccess(status: .allowed),
            pads: ControllerStack(source: source, defaults: defaults),
            network: TestNetwork.stack(defaults: defaults, remembered: [TestNetwork.satellite("den")]),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults)
        )
        model.startSetup(.input)
        model.pickSetupInput(.bluetooth)
        XCTAssertEqual(model.setup?.step, .bluetoothPairing, "selecting Bluetooth controller stops on guidance step instead of binding nil")
        XCTAssertEqual(model.setup?.canGoBack, true)

        source.slots = [ControllerSlot(id: "bt-1", name: "DualSense", link: .bluetooth, family: .dualSense)]
        for _ in 0 ..< 50 where model.setup?.step == .bluetoothPairing {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.setup?.step, .pickPC, "attaching a Bluetooth GCController advances cleanly to Destination")
        XCTAssertEqual(model.setup?.draft.input, .detectedPad(id: "bt-1", family: .dualSense))

        model.pickSetupDestination(den)
        XCTAssertEqual(model.setup?.step, .review)
        model.bindSetup()
        XCTAssertEqual(model.network.hub.bindings, ["bt-1": "mid:den"])
    }

    func testSelectingBluetoothWithExistingBluetoothPadStaysOnStepUntilPickedOrNewPadConnects() async throws {
        let defaults = try TestDefaults.fresh(self)
        let existing = ControllerSlot(id: "bt-existing", name: "Xbox Wireless", link: .bluetooth, family: .xbox)
        let source = FakeControllerSource(slots: [existing])
        let model = AppModel(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: AnsweredLocalNetworkAccess(status: .allowed),
            pads: ControllerStack(source: source, defaults: defaults),
            network: TestNetwork.stack(defaults: defaults, remembered: [TestNetwork.satellite("den")]),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults)
        )
        model.startSetup(.input)
        model.pickSetupInput(.bluetooth)
        XCTAssertEqual(model.setup?.step, .bluetoothPairing)

        source.slots = [existing, ControllerSlot(id: "bt-new", name: "DualSense", link: .bluetooth, family: .dualSense)]
        for _ in 0 ..< 50 where model.setup?.step == .bluetoothPairing {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.setup?.step, .pickPC)
        XCTAssertEqual(model.setup?.draft.input, .detectedPad(id: "bt-new", family: .dualSense))
    }
}

@MainActor
final class AppModelSetupCustomConnectionTests: XCTestCase {

    private func moonlightSetupModel(
        gateway: ScriptedMoonlightGateway,
        pairedHost: MoonlightHost? = nil
    ) throws -> (model: AppModel, moonlight: MoonlightConnectionManager) {
        let defaults = try TestDefaults.fresh(self)
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: gateway,
            identity: nil,
            edges: FakeMoonlightEdges(),
            discover: { [] }
        )
        if let pairedHost {
            var record = RememberedMoonlightHost(host: pairedHost, paired: true)
            record.uniqueId = pairedHost.uniqueId
            moonlight.store.put(record)
            moonlight.publishRemembered()
        }
        let model = AppModel(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: AnsweredLocalNetworkAccess(status: .allowed),
            pads: ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad]), defaults: defaults),
            network: TestNetwork.stack(defaults: defaults, moonlight: moonlight),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults)
        )
        return (model, moonlight)
    }

    func testCancellingCustomSatelliteStaysOnStepTwo() throws {
        let fixture = try SatelliteModelFixture(self, localNetwork: .recorded)
        defer { fixture.tearDown() }
        fixture.model.startSetup(.input)
        fixture.model.pickSetupInput(.detectedPad(id: "pad", family: .dualSense))
        XCTAssertEqual(fixture.model.setup?.step, .localNetworkPrimer)

        XCTAssertTrue(fixture.model.addByAddress("127.0.0.1:\(fixture.ports.rest)", udpPort: "\(fixture.ports.udp)"))
        XCTAssertEqual(fixture.model.setup?.step, .localNetworkPrimer, "must not advance to Review while connecting")
        XCTAssertNil(fixture.model.setup?.draft.destination)

        fixture.model.cancelCustomConnection()
        XCTAssertEqual(fixture.model.setup?.step, .localNetworkPrimer)
        XCTAssertNil(fixture.model.setup?.draft.destination)
    }

    func testCancellingCustomMoonlightStaysOnStepTwo() async throws {
        let gateway = ScriptedMoonlightGateway()
        let hold = gateway.holdPlain("/serverinfo")
        let (mlModel, _) = try moonlightSetupModel(gateway: gateway)
        mlModel.startSetup(.input)
        mlModel.pickSetupInput(.detectedPad(id: "pad", family: .dualSense))
        XCTAssertEqual(mlModel.setup?.step, .pickPC)

        XCTAssertTrue(mlModel.connectCustomMoonlight("10.0.0.88"))
        XCTAssertEqual(mlModel.setup?.step, .pickPC)
        for _ in 0 ..< 50 where !hold.asked {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(hold.asked)

        mlModel.cancelCustomConnection()
        hold.answer(.init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
        await Task.yield()
        XCTAssertEqual(mlModel.setup?.step, .pickPC)
        XCTAssertNil(mlModel.setup?.draft.destination)
    }

    func testCustomSatelliteSuccessAdvancesToReviewAndBindBindsToIt() async throws {
        let fixture = try SatelliteModelFixture(self, localNetwork: .recorded)
        defer { fixture.tearDown() }
        fixture.prePair()

        fixture.model.startSetup(.input)
        fixture.model.pickSetupInput(.detectedPad(id: "pad", family: .dualSense))
        XCTAssertEqual(fixture.model.setup?.step, .localNetworkPrimer)

        XCTAssertTrue(fixture.model.addByAddress("127.0.0.1:\(fixture.ports.rest)", udpPort: "\(fixture.ports.udp)"))
        XCTAssertEqual(fixture.model.setup?.step, .localNetworkPrimer, "stays on Step 2 until Satellite link settles")

        let advanced = await fixture.waitUntil { fixture.model.setup?.step == .review }
        XCTAssertTrue(advanced)
        XCTAssertEqual(fixture.model.setup?.draft.destination, .satellite(id: fixture.serverId))

        fixture.model.bindSetup()
        XCTAssertEqual(fixture.model.network.hub.bindings, ["pad": fixture.serverId])
    }

    func testCustomPairedMoonlightSuccessAdvancesToReviewAndBindBindsToIt() async throws {
        let gateway = ScriptedMoonlightGateway()
        let host = MoonlightHost(name: "Living Room", address: "10.0.0.5", uniqueId: "abc")
        gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
        let (mlModel, moonlight) = try moonlightSetupModel(gateway: gateway, pairedHost: host)

        mlModel.startSetup(.input)
        mlModel.pickSetupInput(.detectedPad(id: "pad", family: .dualSense))
        XCTAssertEqual(mlModel.setup?.step, .pickPC)

        XCTAssertTrue(mlModel.connectCustomMoonlight("10.0.0.5"))
        for _ in 0 ..< 50 where mlModel.setup?.step == .pickPC {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(mlModel.setup?.step, .review)
        XCTAssertEqual(mlModel.setup?.draft.destination, .moonlightHost(id: host.id))
        XCTAssertEqual(mlModel.connectionsFacts.addedMoonlightByAddress?.hostId, host.id)

        mlModel.bindSetup()
        XCTAssertEqual(mlModel.network.hub.bindings, ["pad": host.id])
        XCTAssertEqual(mlModel.bindingProgress, .done)
        moonlight.applyDesired([:])
        await moonlight.awaitQuiet()
    }

    func testCustomUnpairedMoonlightCancelAndPairSuccessLifecycle() async throws {
        let gateway = ScriptedMoonlightGateway()
        let host = MoonlightHost(name: "Office", address: "10.0.0.9", uniqueId: "xyz")
        gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.unpairedInfo))
        let (mlModel, moonlight) = try moonlightSetupModel(gateway: gateway)

        mlModel.startSetup(.input)
        mlModel.pickSetupInput(.detectedPad(id: "pad", family: .dualSense))
        XCTAssertTrue(mlModel.connectCustomMoonlight("10.0.0.9"))
        for _ in 0 ..< 50 where mlModel.moonlightPairingTargetId == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(mlModel.moonlightPairingTargetId, host.id)
        XCTAssertEqual(mlModel.setup?.step, .pickPC, "PairSheet opening keeps Setup on Step 2")

        mlModel.cancelPairing(host.id)
        XCTAssertEqual(mlModel.setup?.step, .pickPC, "cancelling PairSheet stays on Step 2")
        XCTAssertNil(mlModel.setup?.draft.destination)

        XCTAssertTrue(mlModel.connectCustomMoonlight("10.0.0.9"))
        for _ in 0 ..< 50 where mlModel.moonlightPairingTargetId == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        moonlight.store.put(RememberedMoonlightHost(host: host, paired: true))
        moonlight.publishRemembered()
        moonlight.emit(.paired(host))
        XCTAssertEqual(mlModel.setup?.step, .review)
        XCTAssertEqual(mlModel.setup?.draft.destination, .moonlightHost(id: host.id))
        mlModel.bindSetup()
        XCTAssertEqual(mlModel.network.hub.bindings, ["pad": host.id])
        moonlight.applyDesired([:])
        await moonlight.awaitQuiet()
    }
}
