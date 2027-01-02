// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Layer-3 non-`@Observable` coordinator publishing where each bound pad's
/// input goes and where its feedback returns: the processor's routes, the
/// satellites' return paths and slot flags, Moonlight's feedback, and the
/// pads each Moonlight host is asked to carry.
@MainActor
package final class PadRoutingCoordinator {
    struct Hooks {
        var readOnScreenCapabilities: (@MainActor () -> ControllerCapabilities?)?
        var readForwardingFlags: (@MainActor (String) -> ForwardingFlags)?
        var onPushTrackpadPicks: (@MainActor () -> Void)?
        var onSyncOnScreenBattery: (@MainActor () -> Void)?
        var onSyncDiscovery: (@MainActor () -> Void)?
    }

    let routing = InputRouting()

    private let pads: ControllerStack
    private let network: NetworkStack
    private let returnPaths: ReturnPathRouter
    private let moonlightFeedback: MoonlightFeedbackRouter
    private var lastDesired: [String: [MoonlightPadRequest]] = [:]
    /// Slots currently wired to a live, rumble-enabled session (`slotId -> connectionId`)
    /// so unbind, rebind, session end/drop, detach, or rumble toggle-off stops motors (`X-21`).
    private var activeRumbleConnectionBySlot: [String: String] = [:]
    private var hooks = Hooks()

    package init(pads: ControllerStack, network: NetworkStack) {
        self.pads = pads
        self.network = network
        returnPaths = ReturnPathRouter(feedback: pads.source.feedback)
        moonlightFeedback = MoonlightFeedbackRouter(feedback: pads.source.feedback)
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
    }

    /// The on-screen pad as a PC is told of it; without motion until the
    /// play surface says what this device carries.
    var onScreenCapabilities: ControllerCapabilities {
        hooks.readOnScreenCapabilities?()
            ?? ControllerCapabilities(hasMotion: false, hasTouchpad: true, hasRumble: true, hasBattery: true)
    }

    func wireMoonlightFeedback() {
        moonlightFeedback.wire(network.moonlight.connections)
    }

    /// Lets the next refresh tell the Moonlight hosts their pads again, even
    /// when the pads did not change: a host's id did.
    func forgetMoonlightDesire() {
        lastDesired = [:]
    }

    func refresh() {
        let snapshot = currentSnapshot()
        routing.publish(snapshot, to: pads.source.processor)
        returnPaths.wire(network.wifi.connections.mapValues { $0 as any FeedbackRouteTarget })
        returnPaths.route(snapshot, global: pads.features.flags)
        moonlightFeedback.route(snapshot, global: pads.features.flags)
        stopRumbleForEndedRoutes()
        pushSlotFlags()
        hooks.onPushTrackpadPicks?()
        refreshMoonlightDesire()
        hooks.onSyncOnScreenBattery?()
        hooks.onSyncDiscovery?()
    }

    func pushSlotFlags() {
        for conn in network.wifi.connections.values {
            conn.setSlotFlags(Dictionary(uniqueKeysWithValues: conn.boundSlotIds.map { ($0, forwardingFlags(for: $0)) }))
        }
    }

    private func forwardingFlags(for slotId: String) -> ForwardingFlags {
        hooks.readForwardingFlags?(slotId) ?? pads.features.flags
    }

    private func currentSnapshot() -> RoutingSnapshot {
        var snapshot = RoutingSnapshot()
        for (slotId, connectionId) in network.hub.bindings {
            let flags = forwardingFlags(for: slotId)
            if let conn = network.wifi.get(connectionId) {
                addSatelliteRoute(&snapshot, slotId: slotId, conn: conn, flags: flags)
            } else if let host = network.moonlight.connections[connectionId] {
                let number = host.link.pad(for: slotId)?.number ?? 0
                snapshot.bySlot[slotId] = Route(
                    sink: MoonlightPadSink(link: host.link, slotId: slotId),
                    slot: SlotIndex(Int(number)),
                    flags: flags
                )
            }
        }
        return snapshot
    }

    private func addSatelliteRoute(_ snapshot: inout RoutingSnapshot, slotId: String, conn: WifiConnection, flags: ForwardingFlags) {
        guard let index = conn.controllerIndex(of: slotId) else { return }
        if let client = conn.client {
            snapshot.bySlot[slotId] = Route(sink: client, slot: SlotIndex(index), flags: flags)
        }
        let pad = SatellitePadKey(connectionId: conn.id, controllerIndex: index)
        snapshot.bySatellitePad[pad] = BoundSlotRoute(slotId: slotId, flags: flags)
    }

    private func stopRumbleForEndedRoutes() {
        let next = activeRumbleConnections()
        for (slotId, oldConnectionId) in activeRumbleConnectionBySlot where next[slotId] != oldConnectionId {
            pads.source.feedback.stopRumble(for: slotId)
        }
        activeRumbleConnectionBySlot = next
    }

    private func activeRumbleConnections() -> [String: String] {
        var active: [String: String] = [:]
        for (slotId, connectionId) in network.hub.bindings {
            guard ReturnPathRouting.shouldVibrate(flags: forwardingFlags(for: slotId)) else { continue }
            if let conn = network.wifi.get(connectionId), conn.hasLiveSession || conn.client != nil,
               conn.controllerIndex(of: slotId) != nil
            {
                active[slotId] = connectionId
            } else if let host = network.moonlight.connections[connectionId], host.isStreaming {
                active[slotId] = connectionId
            }
        }
        return active
    }

    private func refreshMoonlightDesire() {
        let moonlight = network.moonlight
        let carriable = pads.slots + [ControllerSlot(id: onScreenSlotId, name: "", capabilities: onScreenCapabilities)]
        let types = Dictionary(uniqueKeysWithValues: moonlight.rememberedHosts.map { ($0.id, $0.emulatedType) })
        let desired = MoonlightDesire.desiredPads(
            bindings: network.hub.bindings,
            hostIds: Set(types.keys).union(moonlight.connections.keys),
            slots: carriable,
            bindingTypes: Dictionary(moonlight.rememberedBindings.map { ($0.slotId, $0.controllerType) }) { _, last in last },
            hostTypes: { types[$0] ?? Int(MoonlightControllerType.auto) },
            preferences: pads.switches.state,
            global: pads.features.flags
        )
        guard desired != lastDesired else { return }
        lastDesired = desired
        moonlight.applyDesired(desired)
    }
}
