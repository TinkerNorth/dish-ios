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

/// The setup intents through `AppContainer`: each applies the machine to the
/// container's walk and runs what it asks for.
@MainActor
final class AppModelSetupTests: XCTestCase {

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
        try AppContainer(defaults: TestDefaults.fresh(self))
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
        for _ in 0 ..< 50 where container.controllersStore.setup?.step == .bluetoothPairing {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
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
        for _ in 0 ..< 50 where container.controllersStore.setup?.step == .bluetoothPairing {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(container.controllersStore.setup?.step, .pickPC)
        XCTAssertEqual(container.controllersStore.setup?.draft.input, .detectedPad(id: "bt-new", family: .dualSense))
    }
}

@MainActor
final class AppModelSetupCustomConnectionTests: XCTestCase {

    private func moonlightSetupContainer(
        gateway: ScriptedMoonlightGateway,
        pairedHost: MoonlightHost? = nil
    ) throws -> (container: AppContainer, moonlight: MoonlightConnectionManager) {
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
        let container = AppContainer(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            streamSettings: StreamSettingsStores(defaults: defaults),
            padArrange: PadArrangeStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: AnsweredLocalNetworkAccess(status: .allowed),
            pads: ControllerStack(source: FakeControllerSource(slots: [SatelliteModelFixture.pad]), defaults: defaults),
            network: TestNetwork.stack(defaults: defaults, moonlight: moonlight),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults)
        )
        return (container, moonlight)
    }

    func testCancellingCustomSatelliteStaysOnStepTwo() throws {
        let fixture = try SatelliteModelFixture(self, localNetwork: .recorded)
        defer { fixture.tearDown() }
        fixture.container.controllersStore.startSetup(.input)
        fixture.container.controllersStore.pickSetupInput(.detectedPad(id: "pad", family: .dualSense))
        XCTAssertEqual(fixture.container.controllersStore.setup?.step, .localNetworkPrimer)

        XCTAssertTrue(fixture.container.connectionsStore.addByAddress("127.0.0.1:\(fixture.ports.rest)", udpPort: "\(fixture.ports.udp)"))
        XCTAssertEqual(fixture.container.controllersStore.setup?.step, .localNetworkPrimer, "must not advance to Review while connecting")
        XCTAssertNil(fixture.container.controllersStore.setup?.draft.destination)

        fixture.container.connectionsStore.cancelCustomConnection()
        XCTAssertEqual(fixture.container.controllersStore.setup?.step, .localNetworkPrimer)
        XCTAssertNil(fixture.container.controllersStore.setup?.draft.destination)
    }

    func testCancellingCustomMoonlightStaysOnStepTwo() async throws {
        let gateway = ScriptedMoonlightGateway()
        let hold = gateway.holdPlain("/serverinfo")
        let (mlContainer, _) = try moonlightSetupContainer(gateway: gateway)
        mlContainer.controllersStore.startSetup(.input)
        mlContainer.controllersStore.pickSetupInput(.detectedPad(id: "pad", family: .dualSense))
        XCTAssertEqual(mlContainer.controllersStore.setup?.step, .pickPC)

        XCTAssertTrue(mlContainer.connectionsStore.connectCustomMoonlight("10.0.0.88"))
        XCTAssertEqual(mlContainer.controllersStore.setup?.step, .pickPC)
        for _ in 0 ..< 50 where !hold.asked {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(hold.asked)

        mlContainer.connectionsStore.cancelCustomConnection()
        hold.answer(.init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
        await Task.yield()
        XCTAssertEqual(mlContainer.controllersStore.setup?.step, .pickPC)
        XCTAssertNil(mlContainer.controllersStore.setup?.draft.destination)
    }

    func testCustomSatelliteSuccessAdvancesToReviewAndBindBindsToIt() async throws {
        let fixture = try SatelliteModelFixture(self, localNetwork: .recorded)
        defer { fixture.tearDown() }
        fixture.prePair()

        fixture.container.controllersStore.startSetup(.input)
        fixture.container.controllersStore.pickSetupInput(.detectedPad(id: "pad", family: .dualSense))
        XCTAssertEqual(fixture.container.controllersStore.setup?.step, .localNetworkPrimer)

        XCTAssertTrue(fixture.container.connectionsStore.addByAddress("127.0.0.1:\(fixture.ports.rest)", udpPort: "\(fixture.ports.udp)"))
        XCTAssertEqual(fixture.container.controllersStore.setup?.step, .localNetworkPrimer, "stays on Step 2 until Satellite link settles")

        let advanced = await fixture.waitUntil { fixture.container.controllersStore.setup?.step == .review }
        XCTAssertTrue(advanced)
        XCTAssertEqual(fixture.container.controllersStore.setup?.draft.destination, .satellite(id: fixture.serverId))

        fixture.container.controllersStore.bindSetup()
        XCTAssertEqual(fixture.container.network.hub.bindings, ["pad": fixture.serverId])
    }

    func testCustomPairedMoonlightSuccessAdvancesToReviewAndBindBindsToIt() async throws {
        let gateway = ScriptedMoonlightGateway()
        let host = MoonlightHost(name: "Living Room", address: "10.0.0.5", uniqueId: "abc")
        gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
        let (mlContainer, moonlight) = try moonlightSetupContainer(gateway: gateway, pairedHost: host)

        mlContainer.controllersStore.startSetup(.input)
        mlContainer.controllersStore.pickSetupInput(.detectedPad(id: "pad", family: .dualSense))
        XCTAssertEqual(mlContainer.controllersStore.setup?.step, .pickPC)

        XCTAssertTrue(mlContainer.connectionsStore.connectCustomMoonlight("10.0.0.5"))
        for _ in 0 ..< 50 where mlContainer.controllersStore.setup?.step == .pickPC {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(mlContainer.controllersStore.setup?.step, .review)
        XCTAssertEqual(mlContainer.controllersStore.setup?.draft.destination, .moonlightHost(id: host.id))
        XCTAssertEqual(mlContainer.connectionsStore.connectionsFacts.addedMoonlightByAddress?.hostId, host.id)

        mlContainer.controllersStore.bindSetup()
        XCTAssertEqual(mlContainer.network.hub.bindings, ["pad": host.id])
        XCTAssertEqual(mlContainer.bindingProgress, .done)
        moonlight.applyDesired([:])
        await moonlight.awaitQuiet()
    }

    func testCustomUnpairedMoonlightCancelAndPairSuccessLifecycle() async throws {
        let gateway = ScriptedMoonlightGateway()
        let host = MoonlightHost(name: "Office", address: "10.0.0.9", uniqueId: "xyz")
        gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.unpairedInfo))
        let (mlContainer, moonlight) = try moonlightSetupContainer(gateway: gateway)

        mlContainer.controllersStore.startSetup(.input)
        mlContainer.controllersStore.pickSetupInput(.detectedPad(id: "pad", family: .dualSense))
        XCTAssertTrue(mlContainer.connectionsStore.connectCustomMoonlight("10.0.0.9"))
        for _ in 0 ..< 50 where mlContainer.moonlightPairingTargetId == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(mlContainer.moonlightPairingTargetId, host.id)
        XCTAssertEqual(mlContainer.controllersStore.setup?.step, .pickPC, "PairSheet opening keeps Setup on Step 2")

        mlContainer.connectionsStore.cancelPairing(host.id)
        XCTAssertEqual(mlContainer.controllersStore.setup?.step, .pickPC, "cancelling PairSheet stays on Step 2")
        XCTAssertNil(mlContainer.controllersStore.setup?.draft.destination)

        XCTAssertTrue(mlContainer.connectionsStore.connectCustomMoonlight("10.0.0.9"))
        for _ in 0 ..< 50 where mlContainer.moonlightPairingTargetId == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        moonlight.store.put(RememberedMoonlightHost(host: host, paired: true))
        moonlight.publishRemembered()
        moonlight.emit(.paired(host))
        XCTAssertEqual(mlContainer.controllersStore.setup?.step, .review)
        XCTAssertEqual(mlContainer.controllersStore.setup?.draft.destination, .moonlightHost(id: host.id))
        mlContainer.controllersStore.bindSetup()
        XCTAssertEqual(mlContainer.network.hub.bindings, ["pad": host.id])
        moonlight.applyDesired([:])
        await moonlight.awaitQuiet()
    }
}
