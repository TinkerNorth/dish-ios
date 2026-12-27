// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The hot path of one Moonlight session: ZERO locks on input, touch, motion,
// battery, and UDP feedback/motion-request callbacks. Topology mutations
// (`acquire`, `release`, `reannounce`, `install`, `clear`) run cold on the
// main actor and publish immutable snapshots into a wait-free `WaitFreeBox`;
// per-pad hot state (`lastReport`, `click`, touch differ, motion rates, sent
// counts) lives in fixed preallocated lock-free per-slot atomics.

import DishCore
import Foundation

/// What the link sends on: the control session in production, a recorder in tests.
protocol MoonlightPadSending: AnyObject, Sendable {
    func sendControllerState(_ frame: MoonlightInput.PadFrame)
    func sendControllerArrival(_ arrival: MoonlightInput.PadArrival)
    func sendControllerReplug(number: UInt8, otherPadsMask: UInt16, arrival: MoonlightInput.PadArrival)
    func sendControllerTouch(controller: UInt8, emission: MoonlightTouchEmission)
    func sendControllerMotion(controller: UInt8, type: UInt8, x: Float, y: Float, z: Float)
    func sendControllerBattery(controller: UInt8, state: UInt8, percentage: UInt8)
}

extension MoonlightControlSession: MoonlightPadSending {}

final class MoonlightPadLink: Sendable {
    /// Cold topology state mutated ONLY on `@MainActor` (never read by hot threads).
    private struct ColdState: Sendable {
        var table = MoonlightPadTable()
        var sender: (any MoonlightPadSending)?
    }

    private struct Announcement {
        let pad: MoonlightPadTable.Pad
        let mask: UInt16
        let live: any MoonlightPadSending
    }

    private struct FrameOut {
        let live: any MoonlightPadSending
        let frame: MoonlightInput.PadFrame
    }

    private let cold = TrackedLock(ColdState(), "moonlight.padLink")
    private let snapshotBox = WaitFreeBox(MoonlightLinkSnapshot(), name: "moonlight.padSnapshot")
    private let padSlots: [LockFreePadSlot] = (0 ..< MoonlightProtocol.maxPads).map(LockFreePadSlot.init)
    private let nowNs: @Sendable () -> Int64

    init(nowNs: @escaping @Sendable () -> Int64 = { Int64(DispatchTime.now().uptimeNanoseconds) }) {
        self.nowNs = nowNs
    }

    // MARK: - Cold topology API (`@MainActor`)

    var pads: [MoonlightPadTable.Pad] {
        cold.withLock { $0.table.pads }
    }

    var activeMask: UInt16 {
        snapshotBox.withValue { $0?.activeMask ?? 0 }
    }

    var count: Int {
        cold.withLock { $0.table.count }
    }

    var isFull: Bool {
        cold.withLock { $0.table.isFull }
    }

    var isLive: Bool {
        snapshotBox.withValue { $0?.sender != nil }
    }

    func pad(for slotId: String) -> MoonlightPadTable.Pad? {
        cold.withLock { $0.table.pad(for: slotId) }
    }

    /// Wait-free slot lookup used on `ThreadRole.moonlightUdp` for host feedback.
    func slot(forController controller: UInt16) -> String? {
        guard controller < UInt16(MoonlightProtocol.maxPads) else { return nil }
        return snapshotBox.withValue { $0?.slotId(for: UInt8(controller)) }
    }

    func motionWanted(_ slotId: String) -> Bool {
        snapshotBox.withValue { snap in
            guard let number = snap?.number(for: slotId) else { return false }
            return padSlots[Int(number)].motionWanted
        }
    }

    func reportsSent(for number: UInt8) -> Int {
        guard Int(number) < MoonlightProtocol.maxPads else { return 0 }
        return padSlots[Int(number)].sentCount.load(ordering: .relaxed)
    }

    func acquire(_ slotId: String, as wanted: MoonlightAnnouncedPad) -> MoonlightPadTable.Pad? {
        let (pad, announcement, nextSnap) = cold.withLock { state -> (MoonlightPadTable.Pad?, Announcement?, MoonlightLinkSnapshot?) in
            let before = state.table.pad(for: slotId)
            let pad = state.table.acquire(slotId, as: wanted)
            guard let pad, before == nil else { return (pad, nil, nil) }
            let snap = Self.buildSnapshot(state)
            let announce = state.sender.map { Announcement(pad: pad, mask: state.table.activeMask, live: $0) }
            return (pad, announce, snap)
        }
        if let nextSnap {
            snapshotBox.store(nextSnap)
        }
        if let announcement {
            announce(announcement)
        }
        return pad
    }

    func release(_ slotId: String) -> Int {
        let result = cold.withLock { state -> (Int, UInt8?, FrameOut?, MoonlightLinkSnapshot?) in
            let number = state.table.release(slotId)
            let remaining = state.table.count
            guard let number else { return (remaining, nil, nil, nil) }
            let snap = Self.buildSnapshot(state)
            let unplug = state.sender.map {
                FrameOut(live: $0, frame: MoonlightInput.PadFrame(controller: number, activeMask: state.table.activeMask))
            }
            return (remaining, number, unplug, snap)
        }
        if let releasedNumber = result.1 {
            padSlots[Int(releasedNumber)].resetHostState(resetCount: false)
        }
        if let nextSnap = result.3 {
            snapshotBox.store(nextSnap)
        }
        if let unplug = result.2 {
            unplug.live.sendControllerState(unplug.frame)
        }
        return result.0
    }

    func reannounce(_ slotId: String, as wanted: MoonlightAnnouncedPad) -> MoonlightPadTable.Pad? {
        let (pad, replug) = cold.withLock { state -> (MoonlightPadTable.Pad?, Announcement?) in
            let pad = state.table.reannounce(slotId, as: wanted)
            guard let pad else { return (nil, nil) }
            let announce = state.sender.map { Announcement(pad: pad, mask: state.table.activeMask, live: $0) }
            return (pad, announce)
        }
        if let pad {
            padSlots[Int(pad.number)].resetHostState(resetCount: false)
        }
        if let replug {
            let others = replug.mask & ~(UInt16(1) << UInt16(replug.pad.number))
            replug.live.sendControllerReplug(number: replug.pad.number, otherPadsMask: others, arrival: replug.pad.arrival)
            replug.live.sendControllerState(MoonlightInput.PadFrame(controller: replug.pad.number, activeMask: replug.mask))
        }
        return pad
    }

    // MARK: - The session

    func install(_ live: any MoonlightPadSending) {
        let (pads, mask, nextSnap) = cold.withLock { state -> ([MoonlightPadTable.Pad], UInt16, MoonlightLinkSnapshot) in
            state.sender = live
            return (state.table.pads, state.table.activeMask, Self.buildSnapshot(state))
        }
        snapshotBox.store(nextSnap)
        for pad in pads {
            announce(Announcement(pad: pad, mask: mask, live: live))
        }
    }

    func clear() {
        let nextSnap = cold.withLock { state -> MoonlightLinkSnapshot in
            state.sender = nil
            state.table.forgetHostState()
            return Self.buildSnapshot(state)
        }
        snapshotBox.store(nextSnap)
        for slot in padSlots {
            slot.resetHostState(resetCount: true)
        }
    }

    private static func buildSnapshot(_ state: ColdState) -> MoonlightLinkSnapshot {
        var names = [String?](repeating: nil, count: MoonlightProtocol.maxPads)
        for pad in state.table.pads {
            let idx = Int(pad.number)
            if idx >= 0, idx < names.count {
                names[idx] = pad.slotId
            }
        }
        return MoonlightLinkSnapshot(sender: state.sender, activeMask: state.table.activeMask, slotIds: names)
    }

    private func announce(_ announcement: Announcement) {
        announcement.live.sendControllerArrival(announcement.pad.arrival)
        announcement.live.sendControllerState(MoonlightInput.PadFrame(controller: announcement.pad.number, activeMask: announcement.mask))
    }

    // MARK: - HOT PATH (ZERO LOCKS — controller callback & UDP transport threads)

    func sendReport(_ slotId: String, _ report: GamepadReport) {
        snapshotBox.withValue { snap in
            guard let snap, let live = snap.sender, let number = snap.number(for: slotId) else { return }
            let frame = padSlots[Int(number)].recordReport(report, activeMask: snap.activeMask)
            live.sendControllerState(frame)
        }
    }

    func sendTouchpad(_ slotId: String, sample: TouchpadSample) {
        snapshotBox.withValue { snap in
            guard let snap, let live = snap.sender, let number = snap.number(for: slotId) else { return }
            padSlots[Int(number)].applyTouch(sample, activeMask: snap.activeMask) { replay, emission in
                if let replay {
                    live.sendControllerState(replay)
                }
                if let emission {
                    live.sendControllerTouch(controller: number, emission: emission)
                }
            }
        }
    }

    func sendMotion(_ slotId: String, _ sample: MotionSample) {
        snapshotBox.withValue { snap in
            guard let snap, let live = snap.sender, let number = snap.number(for: slotId) else { return }
            let slot = padSlots[Int(number)]
            let time = nowNs()
            if slot.shouldSendGyro(nowNs: time) {
                live.sendControllerMotion(
                    controller: number,
                    type: MoonlightMotionType.gyro,
                    x: MoonlightTelemetry.gyroDegreesPerSecond(sample.gyroX),
                    y: MoonlightTelemetry.gyroDegreesPerSecond(sample.gyroY),
                    z: MoonlightTelemetry.gyroDegreesPerSecond(sample.gyroZ)
                )
            }
            if slot.shouldSendAccel(nowNs: time) {
                live.sendControllerMotion(
                    controller: number,
                    type: MoonlightMotionType.accelerometer,
                    x: MoonlightTelemetry.accelMetersPerSecondSquared(sample.accelX),
                    y: MoonlightTelemetry.accelMetersPerSecondSquared(sample.accelY),
                    z: MoonlightTelemetry.accelMetersPerSecondSquared(sample.accelZ)
                )
            }
        }
    }

    func sendBattery(_ slotId: String, level: UInt8, status: BatteryStatus) {
        snapshotBox.withValue { snap in
            guard let snap, let live = snap.sender, let number = snap.number(for: slotId) else { return }
            live.sendControllerBattery(
                controller: number,
                state: MoonlightTelemetry.batteryState(status),
                percentage: MoonlightTelemetry.batteryPercentage(Int(level))
            )
        }
    }

    /// Lock-free `MOTION_EVENT` update from `ThreadRole.moonlightUdp`.
    func onMotionRequest(controller: UInt16, rateHz: UInt16, type: UInt8) {
        guard controller < UInt16(MoonlightProtocol.maxPads) else { return }
        padSlots[Int(controller)].setMotionRequest(rateHz: rateHz, type: type)
    }
}

/// One pad on a Moonlight host, as the routing table targets it: the slot's
/// input onto the host's link, which knows the pad's number; the index the
/// route carries is that number, for the record, and nothing reads it here.
final class MoonlightPadSink: PadSink {
    let link: MoonlightPadLink
    let slotId: String

    init(link: MoonlightPadLink, slotId: String) {
        self.link = link
        self.slotId = slotId
    }

    func send(_ report: GamepadReport, slot _: SlotIndex) {
        link.sendReport(slotId, report)
    }

    func send(_ motion: MotionSample, timestampDeltaUs _: UInt32, slot _: SlotIndex) {
        link.sendMotion(slotId, motion)
    }

    func send(_ touch: TouchpadSample, eventTimeMs _: UInt32, slot _: SlotIndex) {
        link.sendTouchpad(slotId, sample: touch)
    }

    func send(battery: BatteryReading, slot _: SlotIndex) {
        let level = battery.level.map { UInt8(clamping: $0) } ?? MoonlightBatteryState.percentageUnknown
        link.sendBattery(slotId, level: level, status: wireBatteryStatus(battery.state))
    }
}
