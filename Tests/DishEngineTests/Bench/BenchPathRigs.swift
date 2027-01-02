// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishTestSupport
import Foundation
import Synchronization
@testable import DishCore
@testable import DishEngine

enum BenchPathRigError: Error, Equatable, Sendable {
    case socket
    case slotsFull
    case transport
    case handshake
    case padsFull
}

struct BenchPathFeedback: Equatable, Sendable {
    var rumble = 0
    var lightbar = 0
}

/// Counting `FeedbackActuators` using untracked atomics so feedback actuation
/// never allocates or adds `LOCK_STATS` noise on `ThreadRole.feedback`.
final class BenchCountingActuators: FeedbackActuators {
    let rumbles = Atomic<Int>(0)
    let lightbars = Atomic<Int>(0)

    func rumble(_: String, strong _: UInt16, weak _: UInt16, durationMs _: UInt16) {
        rumbles.wrappingAdd(1, ordering: .relaxed)
    }

    func lightbar(_: String, red _: UInt8, green _: UInt8, blue _: UInt8) {
        lightbars.wrappingAdd(1, ordering: .relaxed)
    }

    func triggerEffects(_: String, left _: [UInt8], right _: [UInt8]) {}
    func playerLeds(_: String, player _: Int) {}
    func triggerRumble(_: String, left _: UInt16, right _: UInt16, durationMs _: UInt16) {}

    func idleState(_: String) -> PadIdleState {
        .none
    }

    var snapshot: BenchPathFeedback {
        BenchPathFeedback(
            rumble: rumbles.load(ordering: .acquiring),
            lightbar: lightbars.load(ordering: .acquiring)
        )
    }
}

/// Production Satellite input & return path wired against `BenchLoopbackSatellite`:
/// `PadFeed` -> `GamepadInputProcessor` -> `InputRouting` -> `SatelliteClient`
/// -> real loopback UDP -> `BenchLoopbackSatellite`, plus `ReturnPathRouter` ->
/// `PadFeedback` -> `BenchCountingActuators`.
@MainActor
final class BenchSatellitePathRig {
    nonisolated let inputQueues: [DispatchSerialQueue]
    nonisolated let controllerIndices: [Int]
    private nonisolated let padIds: [String]
    private nonisolated let feeds: [PadFeed]
    private nonisolated let client = SatelliteClient()
    private nonisolated let actuators = BenchCountingActuators()
    private let processor: GamepadInputProcessor
    private let connection: WifiConnection
    private let routing = InputRouting()
    private let feedback: PadFeedback
    private let router: ReturnPathRouter

    init(satellitePort: UInt16, token: UInt32, key: SymmetricKey, pads: Int) throws {
        let server = DiscoveredServer(
            name: "Loopback",
            ip: "127.0.0.1",
            udpPort: Int(satellitePort),
            machineId: "loopback-satellite"
        )
        let connection = WifiConnection(id: server.id, server: server)
        let padIds = (0 ..< pads).map { "gc:loopback:pad\($0)" }
        let indices = padIds.compactMap {
            connection.attachSlot($0, controllerType: 0, capabilities: benchRigCapabilities, emulateAs: .dualSense)
        }
        guard indices.count == pads else { throw BenchPathRigError.slotsFull }
        let processor = GamepadInputProcessor(untunedZones: .init())
        self.processor = processor
        self.connection = connection
        self.padIds = padIds
        controllerIndices = indices
        feeds = padIds.map { processor.feed(for: $0) }
        inputQueues = padIds.map { ThreadRole.input.queue(label: "com.tinkernorth.dish.bench.input.\($0)", qos: .userInteractive) }
        let feedbackQueue = ThreadRole.feedback.queue(label: "com.tinkernorth.dish.bench.feedback", qos: .userInteractive)
        feedback = PadFeedback(actuators: actuators, queue: feedbackQueue)
        router = ReturnPathRouter(feedback: feedback)
        try connect(port: satellitePort, token: token, key: key)
    }

    var feedbackCounts: BenchPathFeedback {
        actuators.snapshot
    }

    func reportsCounted() -> UInt64 {
        processor.tallySnapshot().reports.values.reduce(0, +)
    }

    func readLatencySamples() -> Int {
        client.latencySnapshot().samples
    }

    func refreshRouting() {
        let global = ForwardingFlags()
        var bySlot: [String: Route] = [:]
        var bySatellitePad: [SatellitePadKey: BoundSlotRoute] = [:]
        for (pad, slotId) in padIds.enumerated() {
            let index = controllerIndices[pad]
            bySlot[slotId] = Route(sink: client, slot: SlotIndex(index), flags: global)
            bySatellitePad[SatellitePadKey(connectionId: connection.id, controllerIndex: index)] = BoundSlotRoute(
                slotId: slotId,
                flags: global
            )
        }
        let snapshot = RoutingSnapshot(bySlot: bySlot, bySatellitePad: bySatellitePad)
        routing.publish(snapshot, to: processor)
        router.route(snapshot, global: global)
    }

    func stopHeartbeat() {
        client.stopHeartbeat()
    }

    func restartHeartbeat() {
        client.stopHeartbeat()
        client.startHeartbeat()
    }

    func flushSends() {
        client.flushSends()
    }

    func drainFeedback() {
        feedback.queue.sync {}
    }

    func close() {
        client.closeSocket()
        connection.markDisconnected()
        feedback.queue.sync {}
    }

    nonisolated func publish(pad: Int, report: GamepadReport) {
        feeds[pad].publishIfChanged(report)
    }

    nonisolated func sendBattery(pad: Int, level: UInt8) {
        client.sendBattery(controllerIndex: controllerIndices[pad], level: level, status: .discharging)
    }

    private func connect(port: UInt16, token: UInt32, key: SymmetricKey) throws {
        let aimed = client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: port,
            token: token,
            sessionKey: key,
            protocolVersion: ProtocolConstants.protocolVersion
        )
        guard aimed else { throw BenchPathRigError.socket }
        connection.markConnecting()
        connection.markConnected(client: client, connectionId: "loopback", epoch: 0, hooks: SessionHooks())
        router.wire([connection.id: connection])
        refreshRouting()
    }
}

/// Production Moonlight ENet input & return path wired against
/// `BenchLoopbackMoonlightHost`: `PadFeed` -> `MoonlightPadSink` ->
/// `MoonlightPadLink` -> `MoonlightControlSession` -> `UdpControlTransport`
/// -> real loopback UDP -> `BenchLoopbackMoonlightHost`, plus
/// `MoonlightFeedbackRouter` -> `PadFeedback` -> `BenchCountingActuators`.
@MainActor
final class BenchMoonlightPathRig {
    private static let hostId = "loopback-moonlight"
    private static let connectData: UInt32 = 0x0D15_4C0D

    nonisolated let inputQueues: [DispatchSerialQueue]
    nonisolated let padNumbers: [UInt16]
    private nonisolated let feeds: [PadFeed]
    private nonisolated let actuators = BenchCountingActuators()
    private let padIds: [String]
    private let processor: GamepadInputProcessor
    private let routing = InputRouting()
    private let connection: MoonlightConnection
    private let session: MoonlightControlSession
    private let feedback: PadFeedback
    private let router: MoonlightFeedbackRouter

    static func connect(to host: BenchLoopbackMoonlightHost, pads: Int) async throws -> BenchMoonlightPathRig {
        let connection = MoonlightConnection(id: hostId, host: MoonlightHost(name: "Loopback", address: "127.0.0.1"))
        let transport = UdpControlTransport(address: "127.0.0.1", port: host.port)
        guard await transport.start() else { throw BenchPathRigError.transport }
        let session = MoonlightControlSession(
            rikey: host.rikey,
            connectData: connectData,
            transport: transport,
            now: { Int64(benchNow() / 1_000_000) },
            onEvent: { connection.receive($0) },
            onClosed: { connection.linkClosed() }
        )
        guard await session.connect() else {
            session.stop()
            throw BenchPathRigError.handshake
        }
        let rig: BenchMoonlightPathRig
        do {
            rig = try BenchMoonlightPathRig(connection: connection, session: session, pads: pads)
        } catch {
            session.stop()
            throw error
        }
        rig.flushSends()
        let expected = pads * 2
        let announced = await waitUntil(timeout: 2) { host.receivedCount >= expected }
        guard announced else {
            rig.close()
            throw BenchPathRigError.handshake
        }
        return rig
    }

    private init(connection: MoonlightConnection, session: MoonlightControlSession, pads: Int) throws {
        let padIds = (0 ..< pads).map { "gc:loopback-moonlight:pad\($0)" }
        let numbers = padIds.compactMap { connection.acquirePad($0, as: benchMoonlightPad)?.number }
        guard numbers.count == pads else { throw BenchPathRigError.padsFull }
        let processor = GamepadInputProcessor(untunedZones: .init())
        self.padIds = padIds
        self.processor = processor
        self.connection = connection
        self.session = session
        padNumbers = numbers.map(UInt16.init)
        feeds = padIds.map { processor.feed(for: $0) }
        inputQueues = padIds.map { ThreadRole.input.queue(label: "com.tinkernorth.dish.bench.ml.input.\($0)", qos: .userInteractive) }
        let feedbackQueue = ThreadRole.feedback.queue(label: "com.tinkernorth.dish.bench.ml.feedback", qos: .userInteractive)
        feedback = PadFeedback(actuators: actuators, queue: feedbackQueue)
        router = MoonlightFeedbackRouter(feedback: feedback)
        connection.adopt(session: session, pinger: nil, appId: nil, appName: nil)
        router.wire([connection.id: connection])
        refreshRouting()
    }

    var feedbackCounts: BenchPathFeedback {
        actuators.snapshot
    }

    func refreshRouting() {
        let global = ForwardingFlags()
        var bySlot: [String: Route] = [:]
        for (pad, slotId) in padIds.enumerated() {
            bySlot[slotId] = Route(
                sink: MoonlightPadSink(link: connection.link, slotId: slotId),
                slot: SlotIndex(Int(padNumbers[pad])),
                flags: global
            )
        }
        let snapshot = RoutingSnapshot(bySlot: bySlot)
        router.route(snapshot, global: global)
        routing.publish(snapshot, to: processor)
    }

    func flushSends() {
        session.flushEnetForTesting()
    }

    func drainFeedback() {
        session.flushEventsForTesting()
        feedback.queue.sync {}
    }

    func close() {
        connection.teardown()
        session.stop()
        session.flushEventsForTesting()
        feedback.queue.sync {}
    }

    nonisolated func publish(pad: Int, report: GamepadReport) {
        feeds[pad].publishIfChanged(report)
    }
}

private let benchRigCapabilities = ControllerCapabilities(
    hasMotion: true,
    hasTouchpad: true,
    hasRumble: true,
    hasLightbar: true,
    hasBattery: true,
    hasTriggerEffects: false,
    hasPlayerLeds: false
)

private let benchMoonlightPad = MoonlightAnnouncedPad(
    type: MoonlightControllerType.playStation,
    capabilities: 0xFF,
    supportedButtons: 0x0010_F7FF
)
