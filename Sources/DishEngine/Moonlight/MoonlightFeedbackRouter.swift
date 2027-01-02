// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// One bound pad's way back from a host: its feedback record and the
/// switches in force for it, built on the main actor whenever the routing
/// changes, read on the transport's queue.
struct MoonlightFeedbackRoute {
    let pad: FeedbackPad
    let flags: ForwardingFlags
}

/// What a Moonlight host says back, landed on the pad bound to the number
/// it names; the sibling of ReturnPathRouter. Body rumble and trigger
/// rumble are two host streams onto one pad's two motors, folded per motor
/// (never last-writer-wins, never a sum) behind the controller's Rumble
/// switch; the lamp follows the Light bar switches. A Moonlight rumble has
/// no duration: it holds until the host sends the next, so each is
/// delivered for as long as the actuator allows and a session that drops
/// mid-buzz stops on its own. Each host receives immutable routing snapshots
/// lock-free via `Mailbox` + `ReaderHeld` and folds per-pad rumble mixes in
/// packed 64-bit `Atomic<Int64>` words on its single serial transport queue.
@MainActor
final class MoonlightFeedbackRouter {
    nonisolated static let rumbleHoldMs: UInt16 = 1500

    /// The routes by slot and the global switches, as of the last routing.
    private struct Routes: Sendable {
        var bySlot: [String: MoonlightFeedbackRoute] = [:]
        var global = ForwardingFlags()
    }

    private final class RoutesBox: Sendable {
        let routes: Routes

        init(_ routes: Routes) {
            self.routes = routes
        }
    }

    /// Per-host lock-free feedback state owned by that host's single serial
    /// `moonlightUdp` queue (routes snapshot + reference to the connection's
    /// 4 packed `MoonlightRumbleMix` words).
    private final class HostChannel: Sendable {
        let routesMail = Mailbox<RoutesBox>()
        let routesHeld = ReaderHeld<RoutesBox>()
        let mixes: MoonlightRumbleMixes

        init(mixes: MoonlightRumbleMixes) {
            self.mixes = mixes
        }

        func currentRoutes() -> Routes? {
            if let fresh = routesMail.take() {
                routesHeld.replace(with: fresh)
            }
            return routesHeld.current?.routes
        }
    }

    private let feedback: PadFeedback
    /// Per-host channels, pruned to the pool on every pool change so a
    /// forgotten host that comes back under the same id is wired again.
    private var channels: [String: HostChannel] = [:]
    private var latestRoutesBox = RoutesBox(Routes())

    init(feedback: PadFeedback) {
        self.feedback = feedback
    }

    /// Wire every host in the pool once, and forget the ones that left.
    func wire(_ pool: [String: MoonlightConnection]) {
        channels = channels.filter { pool[$0.key] != nil }
        for (id, conn) in pool where channels[id] == nil {
            let channel = HostChannel(mixes: conn.rumbleMixes)
            channel.routesMail.post(latestRoutesBox)
            channels[id] = channel
            let link = conn.link
            conn.setFeedbackHandler { event in Self.arrived(event, link: link, channel: channel) }
        }
    }

    /// The bindings or a switch changed: every bound slot gets its record
    /// and its switches, whichever kind of PC it is bound to, since a host's
    /// link names only the slots it carries.
    func route(_ snapshot: RoutingSnapshot, global: ForwardingFlags) {
        var next = Routes(global: global)
        for (slotId, route) in snapshot.bySlot {
            next.bySlot[slotId] = MoonlightFeedbackRoute(pad: feedback.pad(for: slotId), flags: route.flags)
        }
        let box = RoutesBox(next)
        latestRoutesBox = box
        for channel in channels.values {
            channel.routesMail.post(box)
        }
    }

    /// Transport queue: the slot the number names, the switch in force for it, then the hop.
    private nonisolated static func arrived(_ event: MoonlightEvent, link: MoonlightPadLink, channel: HostChannel) {
        switch event {
        case let .rumble(controller, low, high):
            rumble(link, channel: channel, controller: controller) { $0.withBody(strong: low, weak: high) }
        case let .rumbleTriggers(controller, left, right):
            rumble(link, channel: channel, controller: controller) { $0.withTriggers(left: left, right: right) }
        case let .rgbLed(controller, red, green, blue):
            guard let slotId = link.slot(forController: controller), let route = lightbarRoute(slotId, channel: channel) else { return }
            route.pad.post(lightbarRed: red, green: green, blue: blue)
        case let .adaptiveTriggers(controller, _, typeLeft, typeRight, left, right):
            guard let slotId = link.slot(forController: controller),
                  let route = channel.currentRoutes()?.bySlot[slotId] else { return }
            var leftBlock = [UInt8](repeating: 0, count: ProtocolConstants.triggerEffectBlockBytes)
            var rightBlock = [UInt8](repeating: 0, count: ProtocolConstants.triggerEffectBlockBytes)
            leftBlock[0] = typeLeft
            rightBlock[0] = typeRight
            for idx in 0 ..< min(left.count, 10) {
                leftBlock[idx + 1] = left[idx]
            }
            for idx in 0 ..< min(right.count, 10) {
                rightBlock[idx + 1] = right[idx]
            }
            route.pad.post(triggerEffectsLeft: leftBlock, right: rightBlock)
        case let .playerLeds(controller, ledMask):
            guard let slotId = link.slot(forController: controller),
                  let route = channel.currentRoutes()?.bySlot[slotId] else { return }
            let playerIndex = ledMask == 0 ? -1 : Int(ledMask.trailingZeroBitCount)
            route.pad.post(player: playerIndex)
        case .hdrMode, .motionRequest, .termination, .unknown:
            break
        }
    }

    /// Low frequency is the large motor, which the actuators call strong.
    private nonisolated static func rumble(
        _ link: MoonlightPadLink,
        channel: HostChannel,
        controller: UInt16,
        fold: (MoonlightRumbleMix) -> MoonlightRumbleMix
    ) {
        guard controller < UInt16(MoonlightProtocol.maxPads), let slotId = link.slot(forController: controller) else { return }
        let idx = Int(controller)
        let next = fold(unpackRumbleMix(channel.mixes.loadRelaxed(controller: idx)))
        channel.mixes.storeRelaxed(packRumbleMix(next), controller: idx)
        let mixed = next.mixed
        guard let route = channel.currentRoutes()?.bySlot[slotId], ReturnPathRouting.shouldVibrate(flags: route.flags) else { return }
        route.pad.post(rumbleStrong: mixed.strong, weak: mixed.weak, durationMs: Self.rumbleHoldMs)
    }

    /// The light bar needs the global switch and the controller's own.
    private nonisolated static func lightbarRoute(_ slotId: String, channel: HostChannel) -> MoonlightFeedbackRoute? {
        guard let current = channel.currentRoutes(), let route = current.bySlot[slotId],
              ReturnPathRouting.shouldApplyLightbar(flags: current.global),
              ReturnPathRouting.shouldApplyLightbar(flags: route.flags) else { return nil }
        return route
    }
}

private func packRumbleMix(_ mix: MoonlightRumbleMix) -> Int64 {
    Int64(mix.bodyStrong)
        | Int64(mix.bodyWeak) << 16
        | Int64(mix.triggerLeft) << 32
        | Int64(mix.triggerRight) << 48
}

private func unpackRumbleMix(_ word: Int64) -> MoonlightRumbleMix {
    var mix = MoonlightRumbleMix()
    mix.bodyStrong = UInt16(truncatingIfNeeded: word)
    mix.bodyWeak = UInt16(truncatingIfNeeded: word >> 16)
    mix.triggerLeft = UInt16(truncatingIfNeeded: word >> 32)
    mix.triggerRight = UInt16(truncatingIfNeeded: word >> 48)
    return mix
}
