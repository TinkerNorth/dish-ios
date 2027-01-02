// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import XCTest
@testable import DishEngine

/// End-to-end verification of `X-21`:
/// 1. Every active rumble motor stops immediately (`0, 0, 0`) on unbind,
///    rebind to another PC, Satellite or Moonlight session end/drop, PC forget,
///    controller detach, rumble toggle-off, scene inactive, and scene background.
/// 2. Standing bindings (Satellite and Moonlight) are keyed strictly by each
///    controller's stable identity (`slotId`), never by connection order/index,
///    so using a second controller alone never overwrites an unplugged pad's
///    binding and reattaching in any order restores each pad to its own PC.
@MainActor
final class RumbleStopAndBindingIdentityTests: XCTestCase {

    private let padA = ControllerSlot(
        id: "steam:11111111-1111-1111-1111-111111111111",
        name: "Pad A",
        capabilities: ControllerCapabilities(hasMotion: true, hasTouchpad: true, hasRumble: true, hasLightbar: true),
        family: .dualSense
    )

    private let padB = ControllerSlot(
        id: "steam:22222222-2222-2222-2222-222222222222",
        name: "Pad B",
        capabilities: ControllerCapabilities(hasMotion: true, hasTouchpad: true, hasRumble: true, hasLightbar: true),
        family: .xbox
    )

    private func drainFeedback(_ source: FakeControllerSource) {
        source.feedback.queue.sync {}
    }

    private func lastRumble(for slotId: String, in source: FakeControllerSource) -> RecordingActuators.Actuation? {
        drainFeedback(source)
        return source.actuators.actuations.last { actuation in
            guard case let .rumble(id, _, _, _) = actuation else { return false }
            return id == slotId
        }
    }

    private func assertStopped(_ slotId: String, in source: FakeControllerSource, _ message: String) {
        XCTAssertEqual(
            lastRumble(for: slotId, in: source),
            .rumble(slotId, strong: 0, weak: 0, durationMs: 0),
            message
        )
    }

    private func startBuzz(_ slotId: String, in source: FakeControllerSource) {
        source.feedback.pad(for: slotId).post(rumbleStrong: 42000, weak: 18000, durationMs: 1500)
        XCTAssertEqual(
            lastRumble(for: slotId, in: source),
            .rumble(slotId, strong: 42000, weak: 18000, durationMs: 1500)
        )
    }

    func testSatelliteRumbleStopsOnUnbindRebindSessionDropToggleOffAndForget() throws {
        let defaults = try TestDefaults.fresh(self)
        let source = FakeControllerSource(slots: [padA])
        let container = makeCoordinatorTestContainer(defaults: defaults, source: source)
        let den = container.poolSatellite("den")
        let office = container.poolSatellite("office")
        den.setSessionState(.live)
        office.setSessionState(.live)

        container.controllersStore.bind(slotId: padA.id, to: den.id)
        startBuzz(padA.id, in: source)
        container.controllersStore.unbind(slotId: padA.id)
        assertStopped(padA.id, in: source, "unbind stops active rumble")

        container.controllersStore.bind(slotId: padA.id, to: den.id)
        startBuzz(padA.id, in: source)
        container.controllersStore.bind(slotId: padA.id, to: office.id)
        assertStopped(padA.id, in: source, "rebinding to another live PC stops the prior PC's rumble")

        startBuzz(padA.id, in: source)
        office.setSessionState(.idle)
        container.coordinators.routes.refresh()
        assertStopped(padA.id, in: source, "session drop stops active rumble")

        office.setSessionState(.live)
        container.coordinators.routes.refresh()
        startBuzz(padA.id, in: source)
        container.controllersStore.setControllerFeature(slotId: padA.id, .rumble, enabled: false)
        assertStopped(padA.id, in: source, "disabling per-controller rumble stops active motors")

        container.controllersStore.setControllerFeature(slotId: padA.id, .rumble, enabled: true)
        startBuzz(padA.id, in: source)
        container.connectionsStore.forget(office.id)
        assertStopped(padA.id, in: source, "forgetting the PC stops active rumble")
    }

    func testRumbleStopsOnControllerDetachSceneInactiveAndBackground() throws {
        let defaults = try TestDefaults.fresh(self)
        let source = FakeControllerSource(slots: [padA])
        let container = makeCoordinatorTestContainer(defaults: defaults, source: source)
        let den = container.poolSatellite("den")
        den.setSessionState(.live)
        container.controllersStore.bind(slotId: padA.id, to: den.id)

        startBuzz(padA.id, in: source)
        startBuzz(onScreenSlotId, in: source)
        container.enteredInactive()
        assertStopped(padA.id, in: source, "entering inactive stops physical pad rumble")
        assertStopped(onScreenSlotId, in: source, "entering inactive stops on-screen Taptic rumble")

        startBuzz(padA.id, in: source)
        startBuzz(onScreenSlotId, in: source)
        container.enteredBackground()
        assertStopped(padA.id, in: source, "entering background stops physical pad rumble")
        assertStopped(onScreenSlotId, in: source, "entering background stops on-screen Taptic rumble")

        startBuzz(padA.id, in: source)
        source.slots = []
        container.network.hub.keepPresent([onScreenSlotId])
        container.coordinators.routes.refresh()
        assertStopped(padA.id, in: source, "detaching the controller stops its rumble")
    }

    func testMoonlightRumbleStopsImmediatelyWhenSessionDropsOrEnds() async throws {
        let defaults = try TestDefaults.fresh(self)
        let gateway = ScriptedMoonlightGateway()
        gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
        gateway.answerSecure("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
        gateway.answerSecure("/applist", .init(status: 200, body: MoonlightManagerTestCase.appList))
        gateway.answerSecure("/launch", .init(status: 200, body: MoonlightManagerTestCase.launchOk))
        gateway.answerSecure("/cancel", .init(status: 200, body: MoonlightManagerTestCase.cancelled))
        let edges = FakeMoonlightEdges()
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: gateway,
            identity: nil,
            edges: edges,
            discover: { [] },
            random: { Data(repeating: 0x42, count: $0) },
            nonce: { "nonce" }
        )
        let source = FakeControllerSource(slots: [padA])
        let pads = ControllerStack(source: source, defaults: defaults)
        let network = TestNetwork.stack(defaults: defaults, moonlight: moonlight)
        let routes = PadRoutingCoordinator(pads: pads, network: network)
        moonlight.onPoolChanged = { routes.wireMoonlightFeedback()
            routes.refresh()
        }

        let host = MoonlightHost(name: "Living Room", address: "10.0.0.5", uniqueId: "abc")
        moonlight.rememberPaired(host, appId: "1", appName: "Desktop", paired: true, answeredUniqueId: "abc")
        XCTAssertTrue(network.hub.bind(slotId: padA.id, connectionId: host.id, capabilities: padA.capabilities, emulateAs: .dualSense))
        routes.wireMoonlightFeedback()
        routes.refresh()
        await moonlight.awaitQuiet()

        let conn = try XCTUnwrap(moonlight.connection(for: host.id))
        XCTAssertEqual(conn.phase, .streaming)
        conn.receive(.rumble(controller: 0, low: 50000, high: 25000))
        XCTAssertEqual(
            lastRumble(for: padA.id, in: source),
            .rumble(padA.id, strong: 50000, weak: 25000, durationMs: MoonlightFeedbackRouter.rumbleHoldMs)
        )

        // Sudden ENet drop while controller remains bound (phase moves to .failed(.dropped), not .idle)
        conn.linkClosed()
        let dropped = await waitUntil { conn.phase != .streaming }
        XCTAssertTrue(dropped)
        await moonlight.awaitQuiet()
        assertStopped(padA.id, in: source, "Moonlight session drop immediately stops motors even while pad stays bound")
    }

    func testStandingBindingsKeyByControllerIdentityNeverConnectionOrder() throws {
        let defaults = try TestDefaults.fresh(self)
        let hostOne = MoonlightHost(name: "ML One", address: "10.0.0.11", uniqueId: "u1")
        let hostTwo = MoonlightHost(name: "ML Two", address: "10.0.0.12", uniqueId: "u2")

        let run1 = TestNetwork.stack(defaults: defaults)
        let satOne = run1.poolSatellite("sat-1")
        let satTwo = run1.poolSatellite("sat-2")
        XCTAssertTrue(run1.hub.bind(slotId: padA.id, connectionId: satOne.id, capabilities: padA.capabilities, emulateAs: .dualSense))
        XCTAssertTrue(run1.hub.bind(slotId: padB.id, connectionId: satTwo.id, capabilities: padB.capabilities, emulateAs: .xboxWireless))

        // Pad A stays unplugged; ONLY Pad B connects (now at index 0) and rebinds to ML Two.
        let run2 = TestNetwork.stack(defaults: defaults)
        run2.moonlight.rememberPaired(hostOne, paired: true, answeredUniqueId: "u1")
        run2.moonlight.rememberPaired(hostTwo, paired: true, answeredUniqueId: "u2")
        XCTAssertTrue(
            run2.hub.bind(
                slotId: padB.id,
                connectionId: hostTwo.id,
                capabilities: padB.capabilities,
                emulateAs: .xboxWireless,
                pick: .xboxWireless
            )
        )

        // Next run attaches both pads in reversed order [Pad B, Pad A].
        let run3 = TestNetwork.stack(defaults: defaults)
        let due = run3.hub.takeDueStandingBindings(
            present: [padB.id, padA.id],
            satellites: [satOne.id, satTwo.id],
            hosts: [hostOne.id, hostTwo.id]
        )
        let bySlot: [String: String] = Dictionary(uniqueKeysWithValues: due.map { ($0.slotId, $0.connectionId) })
        XCTAssertEqual(bySlot[padA.id], satOne.id, "using Pad B alone must never overwrite unplugged Pad A's standing binding")
        XCTAssertEqual(bySlot[padB.id], hostTwo.id)
    }

    func testMoonlightStandingBindingsPreserveControllerTypePerPadIdentity() throws {
        let defaults = try TestDefaults.fresh(self)
        let hostOne = MoonlightHost(name: "ML One", address: "10.0.0.11", uniqueId: "u1")
        let hostTwo = MoonlightHost(name: "ML Two", address: "10.0.0.12", uniqueId: "u2")

        let run1 = TestNetwork.stack(defaults: defaults)
        run1.moonlight.rememberPaired(hostOne, paired: true, answeredUniqueId: "u1")
        run1.moonlight.rememberPaired(hostTwo, paired: true, answeredUniqueId: "u2")
        XCTAssertTrue(
            run1.hub.bind(
                slotId: padA.id,
                connectionId: hostOne.id,
                capabilities: padA.capabilities,
                emulateAs: .dualSense,
                pick: .dualSense
            )
        )

        let run2 = TestNetwork.stack(defaults: defaults)
        XCTAssertTrue(
            run2.hub.bind(
                slotId: padB.id,
                connectionId: hostTwo.id,
                capabilities: padB.capabilities,
                emulateAs: .xboxWireless,
                pick: .xboxWireless
            )
        )
        let bindings = Dictionary(uniqueKeysWithValues: run2.moonlight.rememberedBindings.map { ($0.slotId, $0) })
        XCTAssertEqual(bindings[padA.id]?.hostId, hostOne.id)
        XCTAssertEqual(bindings[padA.id]?.controllerType, Int(MoonlightControllerType.playStation))
        XCTAssertEqual(bindings[padB.id]?.hostId, hostTwo.id)
        XCTAssertEqual(bindings[padB.id]?.controllerType, Int(MoonlightControllerType.xbox))
    }

    func testStoppingSteamBleSendsZeroRumbleBeforeReleasingRunning2026Pad() throws {
        let source = FakeControllerSource()
        let radios = FakeSteamRadios()
        let clock = ManualSteamClock()
        let pads = SteamBluetoothPads(
            processor: source.processor,
            feedback: source.feedback,
            makeRadio: { radios.make($0, $1) },
            clock: clock,
            batteryTicker: ManualTicker(),
            deviceBattery: FakeDeviceBattery(BatteryReading(level: 50, state: .discharging))
        )
        pads.start()
        pads.links.queue.sync {}
        let radio = try XCTUnwrap(radios.last)
        let padId = UUID()
        let rumbleChar = "100F6CB5-1735-4313-B402-38567131E5F3"
        radio.pair([padId])
        radio.say(.poweredOn)
        radio.connected(padId)
        radio.servicesFound(padId)
        radio.characteristicsFound(padId, [
            "100F6C7A-1735-4313-B402-38567131E5F3",
            "100F6C34-1735-4313-B402-38567131E5F3",
            rumbleChar
        ])
        radio.notify(TritonReportBytes.state(reportId: 0x45).value, from: padId)
        XCTAssertTrue(waitUntilOnRunLoop(timeout: 2) { pads.slots.map(\.id) == [steamSlotId(padId)] })
        pads.links.queue.sync {}

        source.feedback.pad(for: steamSlotId(padId)).post(rumbleStrong: 0x8000, weak: 0x4000, durationMs: 1500)
        pads.links.queue.sync {}
        XCTAssertEqual(radio.writes(to: rumbleChar, of: padId).count, 1)

        pads.stop()
        pads.links.queue.sync {}
        XCTAssertEqual(
            radio.writes(to: rumbleChar, of: padId).last,
            Array(tritonRumbleReport(left: 0, right: 0).dropFirst()),
            "stopping Steam BLE sends an explicit zero-rumble report before releasing a buzzing 2026 pad"
        )
    }
}
