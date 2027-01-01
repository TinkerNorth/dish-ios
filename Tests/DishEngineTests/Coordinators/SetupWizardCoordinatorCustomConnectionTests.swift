// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import XCTest
@testable import DishEngine

@MainActor
final class SetupWizardCoordinatorCustomConnectionTests: XCTestCase {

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
        let asked = await waitUntil { hold.asked }
        XCTAssertTrue(asked)

        mlContainer.connectionsStore.cancelCustomConnection()
        hold.answer(.init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
        let lateAdvance = await waitUntil(timeout: 0.05) { mlContainer.controllersStore.setup?.step != .pickPC }
        XCTAssertFalse(lateAdvance)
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
        let reviewed = await waitUntil { mlContainer.controllersStore.setup?.step != .pickPC }
        XCTAssertTrue(reviewed)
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
        let openedPair = await waitUntil { mlContainer.moonlightPairingTargetId != nil }
        XCTAssertTrue(openedPair)
        XCTAssertEqual(mlContainer.moonlightPairingTargetId, host.id)
        XCTAssertEqual(mlContainer.controllersStore.setup?.step, .pickPC, "PairSheet opening keeps Setup on Step 2")

        mlContainer.connectionsStore.cancelPairing(host.id)
        XCTAssertEqual(mlContainer.controllersStore.setup?.step, .pickPC, "cancelling PairSheet stays on Step 2")
        XCTAssertNil(mlContainer.controllersStore.setup?.draft.destination)

        XCTAssertTrue(mlContainer.connectionsStore.connectCustomMoonlight("10.0.0.9"))
        let reopenedPair = await waitUntil { mlContainer.moonlightPairingTargetId != nil }
        XCTAssertTrue(reopenedPair)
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
