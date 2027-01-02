// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Synchronization

/// One pad's input on its way out. It is published on the one thread the
/// pad's handlers run on, its GameController queue, which alone moves the
/// route it holds, the latch, the motion gate and the touch ids; the main
/// actor sets the dead zones in an atomic word, hands the route over through
/// a mailbox, and reads what the pad last sent from the record under its
/// seqlock. A report takes no lock and builds nothing. Every field is an
/// atomic word or a `let`, so the compiler accepts the feed as `Sendable`
/// with nothing promised past it.
package final class PadFeed: Sendable {
    package let deviceId: String
    package let record = PadRecord()
    /// The pad's dead zones, packed: written by the main actor.
    private let deadzones = Atomic<Int64>(0)
    private let routeMail = Mailbox<RouteBox>()
    private let motionRouteMail = Mailbox<RouteBox>()
    private let touchRouteMail = Mailbox<RouteBox>()
    private let lentTouchRouteMail = Mailbox<RouteBox>()
    private let counters: PadInputCounters

    /// Each publishing thread holds its own single-reader `ReaderHeld<RouteBox>`
    /// so button/stick reports (`ThreadRole.input`), phone motion (CoreMotion
    /// queue), hardware touchpad (`ThreadRole.input`), and lent phone touchpad
    /// / mouse touches (`@MainActor`) never race on the same slot.
    private let route = ReaderHeld<RouteBox>()
    private let motionRoute = ReaderHeld<RouteBox>()
    private let touchRoute = ReaderHeld<RouteBox>()
    private let lentTouchRoute = ReaderHeld<RouteBox>()
    private let latchLow = Atomic<Int64>(0)
    private let latchHigh = Atomic<Int64>(0)
    private let latched = Atomic<Int64>(0)
    private let lastMotionNs = Atomic<Int64>(noMotionYet)
    private let fingers = Atomic<Int64>(0)
    /// Packed `PadFeedOwnershipMode` word: bit 0 = play chords active,
    /// bit 1 = raw gamepad/motion/touchpad forwarding suppressed (`LH-XPLAT-10`).
    let playModeWord = Atomic<UInt64>(0)
    /// Start-hold press timestamp in uptime nanoseconds (`0` when not pressed).
    let chordStartSinceNs = Atomic<UInt64>(0)
    /// Packed chord flags: bit 0 = Start hold fired, bit 1 = overlay chord latched.
    let chordFlags = Atomic<UInt64>(0)
    /// Wait-free callback target notified strictly on rare chord trigger edges.
    let chordCallbacks = WaitFreeBox<PlayChordCallbacks>(nil, name: "input.playChords")
    /// Edge-latch waking `DesktopVirtualMouseDriver` once per neutral -> active transition (`N3`).
    let desktopActivityArmed = Atomic<Bool>(false)

    var isRawGamepadSuppressed: Bool {
        (playModeWord.load(ordering: .acquiring) & 2) != 0
    }

    var arePlayChordsEnabled: Bool {
        (playModeWord.load(ordering: .acquiring) & 1) != 0
    }

    package init(deviceId: String, counters: PadInputCounters = PadInputCounters()) {
        self.deviceId = deviceId
        self.counters = counters
    }

    // MARK: - The main actor's side

    package func useDeadzones(_ zones: GamepadInputProcessor.Deadzones) {
        deadzones.store(zones.packed, ordering: .releasing)
    }

    package func setGamepadForwardingSuppressed(_ suppressed: Bool) {
        while true {
            let current = playModeWord.load(ordering: .acquiring)
            let next = suppressed ? (current | 2) : (current & ~2)
            let (exchanged, _) = playModeWord.compareExchange(
                expected: current,
                desired: next,
                ordering: .acquiringAndReleasing
            )
            if exchanged {
                break
            }
        }
    }

    package func setOwnershipMode(_ mode: PadFeedOwnershipMode) {
        let word: UInt64 = switch mode {
        case .bridgePassThrough: 0
        case .playGameWithChords: 1
        case .playDesktopVirtualMouse: 3
        case .suppressedForUi: 2
        }
        playModeWord.store(word, ordering: .releasing)
        desktopActivityArmed.store(false, ordering: .releasing)
        if (word & 1) == 0 {
            resetPlayChordState()
        }
    }

    package func setPlayChordCallbacks(_ callbacks: PlayChordCallbacks?) {
        chordCallbacks.store(callbacks)
    }

    /// The pad's route from now on; nil sends nothing.
    package func post(route: Route?) {
        let box = RouteBox(route)
        routeMail.post(box)
        motionRouteMail.post(box)
        touchRouteMail.post(box)
        lentTouchRouteMail.post(box)
    }

    // MARK: - The publishing thread's side

    /// Filter a full-state report through the dead zones, record it, stamp
    /// the moment, apply zero-leak Play chords when enabled, and send it.
    package func publish(_ state: GamepadReport, nowNs: UInt64 = uptimeNs()) {
        let filtered = applyDeadzones(state, GamepadInputProcessor.Deadzones(packed: deadzones.load(ordering: .relaxed)))
        record.write(raw: state, filtered: filtered)
        counters.lastInputMs.store(Int(nowNs / 1_000_000), ordering: .releasing)
        publishFiltered(filtered, nowNs: nowNs)
    }

    /// GameController calls a pad's handler for each element that moves, so
    /// one mapped report can come again and again: only a change from the
    /// last one let through is published.
    package func publishIfChanged(_ state: GamepadReport) {
        let low = state.packedLow
        let high = state.packedHigh
        let repeated = latched.load(ordering: .relaxed) != 0
            && latchLow.load(ordering: .relaxed) == low
            && latchHigh.load(ordering: .relaxed) == high
        guard !repeated else { return }
        latchLow.store(low, ordering: .relaxed)
        latchHigh.store(high, ordering: .relaxed)
        latched.store(1, ordering: .relaxed)
        publish(state)
    }

    /// Forward a wire-scaled sample, thinned to the rate limit, measured
    /// from the last emitted sample so a stream of drops never pushes the
    /// deadline forward. Suppressed whenever UI or Desktop Virtual Mouse owns input (`LH-XPLAT-10`).
    package func publishMotion(_ sample: MotionSample, nowNs: UInt64 = uptimeNs()) {
        guard let deltaUs = admitMotion(nowNs: nowNs) else { return }
        record.write(motion: sample)
        guard !isRawGamepadSuppressed, let route = currentMotionRoute(), route.flags.motion else { return }
        route.sink.send(sample, timestampDeltaUs: deltaUs, slot: route.slot)
    }

    /// Hardware controller touchpad path (`ThreadRole.input`): strictly isolated
    /// from `@MainActor` lent touchpad / mouse touches, and gated by `isRawGamepadSuppressed`.
    package func publishTouchpad(_ sample: TouchpadSample, nowNs: UInt64 = uptimeNs()) {
        record.write(touch: sample)
        guard !isRawGamepadSuppressed,
              let route = currentTouchRoute(),
              route.flags.touchpad || route.flags.phoneSurface != nil else { return }
        route.sink.send(sample, eventTimeMs: UInt32(truncatingIfNeeded: nowNs / 1_000_000), slot: route.slot)
    }

    /// Lent phone touchpad / mouse path (`@MainActor`): uses its own dedicated
    /// `ReaderHeld<RouteBox>` and `PadRecord` seqlock so lending onto a DualSense
    /// / DS4 / Steam pad never races hardware `publishTouchpad` on `.input`.
    package func publishLentTouchpad(_ sample: TouchpadSample, nowNs: UInt64 = uptimeNs()) {
        record.write(lentTouch: sample)
        guard let route = currentLentTouchRoute(), route.flags.touchpad || route.flags.phoneSurface != nil else { return }
        route.sink.send(sample, eventTimeMs: UInt32(truncatingIfNeeded: nowNs / 1_000_000), slot: route.slot)
    }

    /// Advance both fingers' ids for one sample and return the ids to stamp
    /// on the wire: each bumps on its finger's fresh contact.
    package func advanceTouchIds(finger0Active: Bool, finger1Active: Bool) -> (finger0: UInt8, finger1: UInt8) {
        let previous = FingerContacts(packed: fingers.load(ordering: .relaxed))
        let next = previous.advanced(finger0Active: finger0Active, finger1Active: finger1Active)
        fingers.store(next.packed, ordering: .relaxed)
        return (next.finger0.id, next.finger1.id)
    }

    func currentRoute() -> Route? {
        if let fresh = routeMail.take() {
            route.replace(with: fresh)
        }
        return route.current?.route
    }

    func sendOnCurrentRoute(_ report: GamepadReport) {
        guard let route = currentRoute() else { return }
        counters.sent.wrappingAdd(1, ordering: .relaxed)
        route.sink.send(report, slot: route.slot)
    }

    private func currentMotionRoute() -> Route? {
        if let fresh = motionRouteMail.take() {
            motionRoute.replace(with: fresh)
        }
        return motionRoute.current?.route
    }

    private func currentTouchRoute() -> Route? {
        if let fresh = touchRouteMail.take() {
            touchRoute.replace(with: fresh)
        }
        return touchRoute.current?.route
    }

    private func currentLentTouchRoute() -> Route? {
        if let fresh = lentTouchRouteMail.take() {
            lentTouchRoute.replace(with: fresh)
        }
        return lentTouchRoute.current?.route
    }

    /// The microseconds since the last sample let through, or nil for one
    /// held back: the first one goes with a zero delta, and after it one per
    /// rate-limit window, never one whose clock did not advance.
    private func admitMotion(nowNs: UInt64) -> UInt32? {
        let previous = lastMotionNs.load(ordering: .relaxed)
        let now = Int64(bitPattern: nowNs)
        guard previous != noMotionYet else {
            lastMotionNs.store(now, ordering: .relaxed)
            return 0
        }
        guard now > previous else { return nil }
        let elapsedNs = UInt64(now - previous)
        guard elapsedNs >= GamepadInputProcessor.motionMinIntervalNs else { return nil }
        lastMotionNs.store(now, ordering: .relaxed)
        return UInt32(clamping: elapsedNs / 1000)
    }
}

/// The motion gate before its first sample.
private let noMotionYet: Int64 = -1

/// The uptime clock in nanoseconds, the stamp a pad's input is measured by.
package func uptimeNs() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
}

/// One finger's last-seen contact and its current wire id.
struct FingerContact: Equatable {
    var wasActive = false
    var id: UInt8 = 0

    func advanced(active: Bool) -> FingerContact {
        FingerContact(wasActive: active, id: nextTouchpadTrackingId(wasActive: wasActive, isActive: active, current: id))
    }
}

/// Both fingers' contacts in one word: each finger's id and whether it was down.
struct FingerContacts: Equatable {
    var finger0 = FingerContact()
    var finger1 = FingerContact()

    init(finger0: FingerContact, finger1: FingerContact) {
        self.finger0 = finger0
        self.finger1 = finger1
    }

    init(packed word: Int64) {
        finger0 = FingerContact(wasActive: word & 1 != 0, id: UInt8(truncatingIfNeeded: word >> 1))
        finger1 = FingerContact(wasActive: word & 1 << 9 != 0, id: UInt8(truncatingIfNeeded: word >> 10))
    }

    var packed: Int64 {
        (finger0.wasActive ? 1 : 0) | Int64(finger0.id) << 1 | (finger1.wasActive ? 1 << 9 : 0) | Int64(finger1.id) << 10
    }

    func advanced(finger0Active: Bool, finger1Active: Bool) -> FingerContacts {
        FingerContacts(finger0: finger0.advanced(active: finger0Active), finger1: finger1.advanced(active: finger1Active))
    }
}
