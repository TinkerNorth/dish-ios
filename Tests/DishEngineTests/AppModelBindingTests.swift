// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Binding a pad to a satellite through `AppContainer`: the apply follows the
/// satellite until it carries the pad, the pad's feed gets the live client
/// as its route and its reports reach the satellite encrypted, the return
/// paths reach the pad, and an unbind, a refusal and a pad that leaves each
/// let the binding go.
@MainActor
final class AppModelBindingTests: XCTestCase {

    private var fixture: SatelliteModelFixture!

    override func setUp() async throws {
        fixture = try SatelliteModelFixture(self)
    }

    override func tearDown() async throws {
        fixture?.tearDown()
        fixture = nil
    }

    private var container: AppContainer {
        fixture.container
    }

    private var feed: PadFeed {
        fixture.source.processor.feed(for: "pad")
    }

    func testBindingToALiveSatelliteAppliesOnItAndRoutesThePadsFeed() async throws {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        XCTAssertEqual(container.bindingProgress, .running(.applyingOnHost))
        let done = await fixture.waitUntil { self.container.bindingProgress == .done }
        XCTAssertTrue(done, "the satellite confirmed the pad: \(container.bindingProgress)")
        XCTAssertEqual(fixture.satellite.appliedControllers.first?["type"] as? Int, 2, "a DualSense is emulated as itself")

        feed.publish(GamepadReport(buttons: 0x0010, lt: 3))
        let frame = try XCTUnwrap(fixture.satellite.awaitFrame(opcode: FakeSatelliteOpcode.input))
        guard case let .input(ctrlIdx, _, _) = frame.detail else { return XCTFail("an input frame: \(frame.detail)") }
        XCTAssertEqual(ctrlIdx, 0, "the pad rides the index it holds")
        XCTAssertEqual(
            container.shellFacts.controllers.first?.destination,
            DestinationFact(id: fixture.serverId, name: "Den PC", health: .online)
        )
    }

    func testBindingToASatelliteWithoutASessionReachesForItAndRidesTheSessionPut() async throws {
        fixture.prePair()
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        XCTAssertEqual(container.bindingProgress, .running(.binding))
        let done = await fixture.waitUntil { self.container.bindingProgress == .done }
        XCTAssertTrue(done, "\(container.bindingProgress)")
        let put = try XCTUnwrap(fixture.satellite.sessionPuts.first)
        XCTAssertEqual((put["controllers"] as? [[String: Any]])?.count, 1, "the descriptor rode the first PUT")
    }

    func testThePadsMotionAndTouchSendThroughTheRouteOnceBound() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        feed.publishMotion(MotionSample(gyroX: 1, gyroY: 2, gyroZ: 3, accelX: 4, accelY: 5, accelZ: 6))
        XCTAssertNotNil(fixture.satellite.awaitFrame(opcode: FakeSatelliteOpcode.motion))
    }

    func testUnbindClearsThePadsRouteAndTheSatelliteLetsItGo() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        let applied = await fixture.waitUntil { self.fixture.satellite.appliedControllers.count == 1 }
        XCTAssertTrue(applied)
        container.controllersStore.unbind(slotId: "pad")
        XCTAssertNil(container.shellFacts.controllers.first?.destination)
        XCTAssertNil(container.routing.table.get("pad"))
        let deleted = await fixture.waitUntil { self.fixture.satellite.appliedControllers.isEmpty }
        XCTAssertTrue(deleted, "the per-slot DELETE reached the satellite")
    }

    func testARefusedPadRollsTheBindingBackAndTheApplyFails() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        fixture.satellite.controllerApplyFailure = "noSlots"
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        let failed = await fixture.waitUntil { self.container.bindingProgress == .failed(.rejected) }
        XCTAssertTrue(failed, "\(container.bindingProgress)")
        XCTAssertEqual(container.network.hub.bindings, [:])
        XCTAssertNil(
            container.connectionsStore.connectionsFacts.paired.first?.notice,
            "the refusal is the apply's word on the pad's row, not the PC's"
        )
    }

    /// A run that failed is moot once the person reaches for the PC again,
    /// or once the host carries the pad after all: its word goes and the
    /// rows read the link.
    func testAFailedRunsWordGoesWhenThePCIsReachedForOrCarriesThePad() {
        container.setTestApplyState(target: ApplyTarget(slotId: "pad", connectionId: fixture.serverId), progress: .failed(.hostUnreachable))
        container.slotConfirmed(connectionId: "other", slotId: "pad")
        XCTAssertEqual(container.bindingProgress, .failed(.hostUnreachable), "another PC's word is not this run's")
        container.slotConfirmed(connectionId: fixture.serverId, slotId: "pad")
        XCTAssertEqual(container.bindingProgress, .idle)
        container.setTestApplyState(target: ApplyTarget(slotId: "pad", connectionId: fixture.serverId), progress: .failed(.rejected))
        container.dismissFailedApply(on: "other")
        XCTAssertEqual(container.bindingProgress, .failed(.rejected))
        container.dismissFailedApply(on: fixture.serverId)
        XCTAssertEqual(container.bindingProgress, .idle)
        container.setTestApplyState(target: ApplyTarget(slotId: "pad", connectionId: fixture.serverId), progress: .running(.binding))
        container.dismissFailedApply(on: fixture.serverId)
        XCTAssertEqual(container.bindingProgress, .running(.binding), "a run under way keeps its word")
        XCTAssertTrue(applyEndedFailed(.failed(.padGone)))
        XCTAssertFalse(applyEndedFailed(.done))
    }

    func testAPadThatLeavesLetsItsBindingGo() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        fixture.source.slots = []
        let released = await fixture.waitUntil { self.container.network.hub.bindings.isEmpty }
        XCTAssertTrue(released)
    }

    func testBindingAPadIOSDoesNotListFails() {
        container.controllersStore.bind(slotId: "ghost", to: fixture.serverId)
        XCTAssertEqual(container.bindingProgress, .failed(.padGone))
    }

    func testTheSatellitesRumbleReachesTheBoundPad() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        let done = await fixture.waitUntil { self.container.bindingProgress == .done }
        XCTAssertTrue(done)
        XCTAssertTrue(fixture.satellite.awaitHeartbeats(atLeast: 1), "the reply path is learned from an uplink")
        XCTAssertTrue(fixture.satellite.injectRumble(ctrlIdx: 0, strong: 30000, weak: 10000, durationMs: 250))
        let actuators = fixture.source.actuators
        let felt = await fixture.waitUntil {
            self.fixture.source.feedback.queue.sync {}
            return actuators.actuations.contains(.rumble("pad", strong: 30000, weak: 10000, durationMs: 250))
        }
        XCTAssertTrue(felt, "the rumble reached the pad bound to its index: \(actuators.actuations)")
    }

    func testAnEmulatePickReachesTheBoundDescriptor() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        let applied = await fixture.waitUntil { self.fixture.satellite.appliedControllers.count == 1 }
        XCTAssertTrue(applied)
        container.controllersStore.setEmulatedType(slotId: "pad", .xboxWireless)
        let retyped = await fixture.waitUntil { self.fixture.satellite.appliedControllers.first?["type"] as? Int == 0 }
        XCTAssertTrue(retyped, "the pick re-sent the pad's descriptor")
    }

    /// The apply fact names the pad and the PC and follows the progress,
    /// and the overlay's dismissal clears it.
    func testTheApplyFactNamesThePadAndThePCAndFollowsTheProgress() async {
        XCTAssertNil(container.shellFacts.apply, "nothing in flight")
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        XCTAssertEqual(
            container.shellFacts.apply,
            ApplyFact(slotId: "pad", connectionId: fixture.serverId, progress: .running(.applyingOnHost))
        )
        let done = await fixture.waitUntil { self.container.shellFacts.apply?.progress == .done }
        XCTAssertTrue(done, "\(container.bindingProgress)")
        container.controllersStore.dismissApply()
        XCTAssertNil(container.shellFacts.apply)
    }

    /// The on-screen gamepad binds like a pad: its route reaches the
    /// satellite, its row names the PC, a pad leaving does not unbind it,
    /// and Stop gamepad closes the screen and keeps the binding, as closing
    /// Android's overlay does.
    func testTheOnScreenGamepadBindsLikeAPadAndStopGamepadKeepsTheBinding() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.openGamepad()
        container.controllersStore.bind(slotId: onScreenSlotId, to: fixture.serverId)
        let done = await fixture.waitUntil { self.container.bindingProgress == .done }
        XCTAssertTrue(done, "\(container.bindingProgress)")
        let onScreen = container.shellFacts.controllers.first { $0.id == onScreenSlotId }
        XCTAssertEqual(onScreen?.destination, DestinationFact(id: fixture.serverId, name: "Den PC", health: .online))
        XCTAssertNotNil(container.routing.table.get(onScreenSlotId), "the slot's feed has its route")

        fixture.source.slots = []
        let padGone = await fixture.waitUntil { self.container.shellFacts.controllers.map(\.id) == [onScreenSlotId] }
        XCTAssertTrue(padGone)
        XCTAssertEqual(container.network.hub.bindings, [onScreenSlotId: fixture.serverId], "a pad leaving unbinds only itself")

        container.stopOnScreenGamepad()
        XCTAssertNil(container.shellFacts.play)
        XCTAssertEqual(container.network.hub.bindings, [onScreenSlotId: fixture.serverId], "the binding outlives the screen")
        XCTAssertNotNil(container.routing.table.get(onScreenSlotId))
        container.controllersStore.unbind(slotId: onScreenSlotId)
        XCTAssertEqual(container.network.hub.bindings, [:])
        XCTAssertNil(container.routing.table.get(onScreenSlotId))
    }

    /// The on-screen gamepad is always one of the controllers, so it binds
    /// with no screen open, from its row like any pad.
    func testTheOnScreenGamepadBindsWithNoScreenOpen() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: onScreenSlotId, to: fixture.serverId)
        let done = await fixture.waitUntil { self.container.bindingProgress == .done }
        XCTAssertTrue(done, "\(container.bindingProgress)")
        XCTAssertEqual(container.network.hub.bindings, [onScreenSlotId: fixture.serverId])
    }

    /// A pad with no touchpad of its own, bound to a satellite that grants
    /// the mouse, is lent the mouse; an Xbox type renders no touchpad, so not
    /// the touchpad; the on-screen controller's screens are its own.
    func testAPadWithNoTouchpadOfItsOwnIsLentTheMouseOnceBound() async throws {
        let xbox = ControllerSlot(
            id: "xbox",
            name: "Xbox Wireless Controller",
            capabilities: ControllerCapabilities(hasRumble: true),
            family: .xbox
        )
        let lent = try SatelliteModelFixture(self, pads: [xbox])
        defer { lent.tearDown() }
        let live = await lent.connectPaired()
        XCTAssertTrue(live)
        XCTAssertEqual(lent.container.shellFacts.controllers.first?.surfaces, [], "unbound, nothing is lent")
        lent.container.controllersStore.bind(slotId: "xbox", to: lent.serverId)
        let done = await lent.waitUntil { lent.container.bindingProgress == .done }
        XCTAssertTrue(done, "\(lent.container.bindingProgress)")
        XCTAssertEqual(lent.container.shellFacts.controllers.first?.surfaces, [.mouse])
        XCTAssertEqual(lent.container.shellFacts.controllers.first { $0.id == onScreenSlotId }?.surfaces, [])
    }

    /// The mouse screen on a slot asks the host for mouse control: the
    /// slot's descriptor declares the mouse and the session PUT requests the
    /// feature, which the satellite grants; closing the screen takes both
    /// back.
    func testTheMouseScreenAsksTheHostForMouseControlWhileItIsOpen() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.controllersStore.bind(slotId: onScreenSlotId, to: fixture.serverId)
        let bound = await fixture.waitUntil { self.container.bindingProgress == .done }
        XCTAssertTrue(bound, "\(container.bindingProgress)")
        let conn = fixture.network.wifi.get(fixture.serverId)
        XCTAssertEqual(conn?.descriptor(for: onScreenSlotId)?.touchpadMode, .off, "an Xbox type renders no touchpad, and no screen asks")
        XCTAssertEqual(conn?.mouseControlGranted, false)

        container.openMouse()
        XCTAssertEqual(container.controllersStore.forwardingFlags(slotId: onScreenSlotId).phoneSurface, .mouse)
        XCTAssertEqual(conn?.descriptor(for: onScreenSlotId)?.touchpadMode, .mouse)
        XCTAssertEqual(conn?.wantsMouseControl, true)
        let granted = await fixture.waitUntil { conn?.mouseControlGranted == true }
        XCTAssertTrue(granted, "the re-PUT asks for the mouse and the satellite grants it")

        container.playStore.closePlay()
        XCTAssertNil(container.controllersStore.forwardingFlags(slotId: onScreenSlotId).phoneSurface)
        XCTAssertEqual(conn?.descriptor(for: onScreenSlotId)?.touchpadMode, .off)
        let released = await fixture.waitUntil { conn?.mouseControlGranted == false }
        XCTAssertTrue(released, "the grant goes with the screen")
    }

    /// The satellite's word on motion comes back with the apply, reaches the
    /// pad's fact while the PC carries it, and goes with the binding.
    func testTheSatellitesMotionWordReachesTheControllersFactAndLeavesWithTheBinding() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        XCTAssertEqual(container.shellFacts.controllers.first?.motion, MotionFact(carries: false, status: nil), "unbound")
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        let done = await fixture.waitUntil { self.container.bindingProgress == .done }
        XCTAssertTrue(done, "\(container.bindingProgress)")
        let good = MotionBackendStatus(sinkSupportedForType: true, backendOk: true)
        XCTAssertEqual(container.shellFacts.controllers.first?.motion, MotionFact(carries: true, status: good))
        container.controllersStore.unbind(slotId: "pad")
        XCTAssertEqual(container.shellFacts.controllers.first?.motion, MotionFact(carries: false, status: nil))
    }
}

extension AppModelBindingTests {
    func testUnifiedDraftSeedPreSelectsSinglePairedPCAndRememberedEmulation() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)
        container.pads.perPcEmulation.remember(.dualShock4, slotId: "pad", connectionId: fixture.serverId)

        let seed = container.controllersStore.unifiedBindingDraftSeed(slotId: "pad")
        XCTAssertEqual(seed, BindingDraftSeed(
            destinationId: fixture.serverId,
            emulateAs: .dualShock4,
            hostEmulateType: nil,
            autoPreselected: true
        ))
        XCTAssertEqual(container.controllersStore.rememberedEmulations(slotId: "pad")[fixture.serverId], .dualShock4)
        XCTAssertTrue(container.connectionsStore.hasLiveSession)
        XCTAssertEqual(container.connectionsStore.connectionsBadgeCount, 0)

        container.controllersStore.applyBindingDraft(slotId: "pad", connectionId: fixture.serverId, emulateAs: .switchPro)
        let applied = await fixture.waitUntil { self.container.bindingProgress == .done }
        XCTAssertTrue(applied)
        let boundSeed = container.controllersStore.unifiedBindingDraftSeed(slotId: "pad")
        XCTAssertEqual(boundSeed.destinationId, fixture.serverId)
        XCTAssertEqual(boundSeed.emulateAs, .switchPro)
        XCTAssertFalse(boundSeed.autoPreselected)
    }

    func testDismissApplyWhileWaitingForLinkCancelsPendingBindAndDisconnects() {
        fixture.prePair()
        container.controllersStore.bind(slotId: "pad", to: fixture.serverId)
        XCTAssertEqual(container.bindingProgress, .running(.binding))
        XCTAssertTrue(container.isWatchingApply)
        XCTAssertEqual(container.network.hub.summary(fixture.serverId)?.live, .connecting)

        container.controllersStore.dismissApply()
        XCTAssertEqual(container.bindingProgress, .failed(.cancelled))
        XCTAssertFalse(container.isWatchingApply)
        XCTAssertNotEqual(container.network.hub.summary(fixture.serverId)?.live, .connecting)
        XCTAssertTrue(fixture.network.wifi.connectTasks.isEmpty)
        XCTAssertEqual(container.network.hub.bindings, [:])
    }
}

@MainActor
final class AppModelApplyCancelTests: XCTestCase {

    private var fixture: SatelliteModelFixture!

    override func setUp() async throws {
        fixture = try SatelliteModelFixture(self)
    }

    override func tearDown() async throws {
        fixture?.tearDown()
        fixture = nil
    }

    private var container: AppContainer {
        fixture.container
    }

    func testDismissApplyDuringApplyingOnHostCancelsAndUnbindsNewBinding() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        container.controllersStore.applyBindingDraft(slotId: "pad", connectionId: fixture.serverId, emulateAs: .xboxWireless)
        XCTAssertEqual(container.bindingProgress, .running(.applyingOnHost))
        XCTAssertTrue(container.isWatchingApply)

        container.controllersStore.dismissApply()
        XCTAssertEqual(container.bindingProgress, .failed(.cancelled))
        XCTAssertFalse(container.isWatchingApply)
        XCTAssertEqual(container.network.hub.bindings, [:])
        XCTAssertNil(container.routing.table.get("pad"))
        XCTAssertNil(container.shellFacts.controllers.first?.destination)
        XCTAssertNil(container.pads.types.typeFor("pad"))
        XCTAssertNil(container.pads.perPcEmulation.remembered(slotId: "pad", connectionId: fixture.serverId))

        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(container.bindingProgress, .failed(.cancelled), "late PUT response never overwrites cancellation")
        XCTAssertEqual(container.network.hub.bindings, [:])
    }

    func testDismissApplyDuringApplyingOnHostRestoresPriorBinding() async {
        let hostId = "moonlight:10.0.0.5"
        let host = MoonlightHost(name: "Study PC", address: "10.0.0.5", uniqueId: "abc")
        fixture.network.moonlight.store.put(RememberedMoonlightHost(host: host, paired: true))
        fixture.network.moonlight.publishRemembered()

        container.controllersStore.applyBindingDraft(
            slotId: "pad",
            connectionId: hostId,
            emulateAs: .dualShock4,
            hostEmulateType: Int(MoonlightControllerType.nintendo)
        )
        XCTAssertEqual(container.network.hub.bindings, ["pad": hostId])
        XCTAssertEqual(container.bindingProgress, .done)
        container.controllersStore.dismissApply()

        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        container.controllersStore.applyBindingDraft(slotId: "pad", connectionId: fixture.serverId, emulateAs: .xboxWireless)
        XCTAssertEqual(container.bindingProgress, .running(.applyingOnHost))

        container.controllersStore.dismissApply()
        XCTAssertEqual(container.bindingProgress, .failed(.cancelled))
        XCTAssertFalse(container.isWatchingApply)
        XCTAssertEqual(container.network.hub.bindings, ["pad": hostId], "cancelling restores the prior destination binding")
        XCTAssertEqual(container.pads.types.typeFor("pad"), .dualShock4)
        XCTAssertEqual(container.network.hub.hostEmulation(slotId: "pad")?.type, Int(MoonlightControllerType.nintendo))
        XCTAssertNil(container.pads.perPcEmulation.remembered(slotId: "pad", connectionId: fixture.serverId))

        fixture.network.moonlight.applyDesired([:])
        await fixture.network.moonlight.awaitQuiet()
    }

    func testDismissApplyDuringSameHostEmulateEditRestoresPriorEmulation() async {
        let live = await fixture.connectPaired()
        XCTAssertTrue(live)

        container.controllersStore.applyBindingDraft(slotId: "pad", connectionId: fixture.serverId, emulateAs: .dualSense)
        let applied = await fixture.waitUntil { self.container.bindingProgress == .done }
        XCTAssertTrue(applied)
        container.controllersStore.dismissApply()

        container.controllersStore.applyBindingDraft(slotId: "pad", connectionId: fixture.serverId, emulateAs: .xboxWireless)
        XCTAssertEqual(container.bindingProgress, .running(.applyingOnHost))

        container.controllersStore.dismissApply()
        XCTAssertEqual(container.bindingProgress, .failed(.cancelled))
        XCTAssertEqual(container.network.hub.bindings, ["pad": fixture.serverId])
        XCTAssertNil(container.pads.types.typeFor("pad"), "reverted back to family DualSense")
        XCTAssertEqual(container.pads.perPcEmulation.remembered(slotId: "pad", connectionId: fixture.serverId), .dualSense)
        let reverted = await fixture.waitUntil { self.fixture.satellite.appliedControllers.first?["type"] as? Int == 2 }
        XCTAssertTrue(reverted, "re-PUT restores DualSense descriptor on satellite")
    }
}
