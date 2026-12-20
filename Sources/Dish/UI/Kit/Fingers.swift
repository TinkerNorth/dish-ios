// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI
import UIKit

/// A finger on a control: which one, by the order it landed in, where it is
/// in the control's bounds (y down), where it landed and when.
struct Finger: Equatable {
    let id: Int
    let location: CGPoint
    let origin: CGPoint
    let landedAt: TimeInterval
}

/// A finger that lifted: where it landed, where it lifted, how long it stayed.
struct FingerLift: Equatable {
    let origin: CGPoint
    let lifted: CGPoint
    let held: TimeInterval
}

/// What a touch surface reports on every change: the fingers on it in the
/// order they landed, the lifts of this change, and the surface's size.
struct FingerChange: Equatable {
    let fingers: [Finger]
    let lifts: [FingerLift]
    let size: CGSize
}

/// A ledger after a lift, with the lift when the ledger knew the finger.
struct LedgerLift<Key: Hashable>: Equatable {
    let ledger: FingerLedger<Key>
    let lift: FingerLift?
}

/// The fingers on one control in the order they landed, each known to the
/// host by its own key; every move returns the next ledger.
struct FingerLedger<Key: Hashable>: Equatable {
    private(set) var fingers: [Finger]
    private var ids: [Key: Int]
    private var issued: Int

    init() {
        self.init(fingers: [], ids: [:], issued: 0)
    }

    private init(fingers: [Finger], ids: [Key: Int], issued: Int) {
        self.fingers = fingers
        self.ids = ids
        self.issued = issued
    }

    mutating func landInPlace(_ key: Key, at location: CGPoint, time: TimeInterval) {
        guard ids[key] == nil else {
            moveInPlace(key, to: location)
            return
        }
        let id = issued
        issued += 1
        ids[key] = id
        fingers.append(Finger(id: id, location: location, origin: location, landedAt: time))
    }

    mutating func moveInPlace(_ key: Key, to location: CGPoint) {
        guard let id = ids[key], let index = fingers.firstIndex(where: { $0.id == id }) else { return }
        let existing = fingers[index]
        fingers[index] = Finger(id: id, location: location, origin: existing.origin, landedAt: existing.landedAt)
    }

    mutating func liftInPlace(_ key: Key, at location: CGPoint, time: TimeInterval) -> FingerLift? {
        guard let id = ids.removeValue(forKey: key), let index = fingers.firstIndex(where: { $0.id == id }) else { return nil }
        let finger = fingers.remove(at: index)
        return FingerLift(origin: finger.origin, lifted: location, held: time - finger.landedAt)
    }

    mutating func cancelInPlace(_ key: Key) {
        guard let id = ids.removeValue(forKey: key) else { return }
        if let index = fingers.firstIndex(where: { $0.id == id }) {
            fingers.remove(at: index)
        }
    }

    func landed(_ key: Key, at location: CGPoint, time: TimeInterval) -> FingerLedger {
        var next = self
        next.landInPlace(key, at: location, time: time)
        return next
    }

    func moved(_ key: Key, to location: CGPoint) -> FingerLedger {
        var next = self
        next.moveInPlace(key, to: location)
        return next
    }

    /// The finger lifts at `location`; its lift says where it came from and
    /// how long it stayed.
    func lifted(_ key: Key, at location: CGPoint, time: TimeInterval) -> LedgerLift<Key> {
        var next = self
        let lift = next.liftInPlace(key, at: location, time: time)
        return LedgerLift(ledger: next, lift: lift)
    }

    /// A finger the system took back leaves without a lift.
    func cancelled(_ key: Key) -> FingerLedger {
        var next = self
        next.cancelInPlace(key)
        return next
    }
}

/// The finger a one-finger control follows: the first that landed, and the
/// next in line once it lifts.
func leadFinger(_ fingers: [Finger]) -> Finger? {
    fingers.first
}

/// Whether a button is held: while any finger is on it.
func holding(_ fingers: [Finger]) -> Bool {
    !fingers.isEmpty
}

/// Whether a lift was a tap: the finger stayed within `slop` of where it
/// landed and lifted within `window`.
func isTap(_ lift: FingerLift, slop: CGFloat, window: TimeInterval) -> Bool {
    let travel = hypot(lift.lifted.x - lift.origin.x, lift.lifted.y - lift.origin.y)
    return travel <= slop && lift.held <= window
}

/// How far the scroll strip's finger moved since the last report, in points
/// and down positive: a new finger starts from where it landed, and a lifted
/// one moved nothing.
func scrollStep(from last: Finger?, to lead: Finger?) -> CGFloat {
    guard let last, let lead, last.id == lead.id else { return 0 }
    return lead.location.y - last.location.y
}

/// A finger in one of the touchpad's slots.
struct SlotFinger: Equatable {
    let id: Int
    let slot: Int
    let location: CGPoint
}

/// The touchpad's slots after its fingers changed: the fingers in their
/// slots, the slots that came free, and the fingers to report, new or moved.
struct SlotStep: Equatable {
    let slotted: [SlotFinger]
    let freed: [Int]
    let moved: [SlotFinger]
}

/// The touchpad's `slots` over the fingers on it: a finger keeps its slot
/// while it is down, newcomers take the free slots in landing order.
/// Uses linear scans over the tiny active finger list (<= 2 slots) to avoid
/// per-frame `Set`, `Dictionary`, and intermediate filter-array allocations.
func slotFingers(_ slotted: [SlotFinger], over fingers: [Finger], slots: Int) -> SlotStep {
    var freed: [Int] = []
    var usedMask: UInt64 = 0
    for entry in slotted {
        if fingers.contains(where: { $0.id == entry.id }) {
            if entry.slot >= 0, entry.slot < 64 {
                usedMask |= UInt64(1) << entry.slot
            }
        } else {
            freed.append(entry.slot)
        }
    }
    var next: [SlotFinger] = []
    var moved: [SlotFinger] = []
    let capacity = min(fingers.count, max(0, slots))
    next.reserveCapacity(capacity)
    moved.reserveCapacity(capacity)
    var candidate = 0
    for finger in fingers {
        if let existing = slotted.first(where: { $0.id == finger.id }) {
            let updated = SlotFinger(id: finger.id, slot: existing.slot, location: finger.location)
            next.append(updated)
            if updated != existing {
                moved.append(updated)
            }
        } else {
            while candidate < slots, isSlotTaken(candidate, usedMask: usedMask, slotted: slotted, next: next, fingers: fingers) {
                candidate += 1
            }
            guard candidate < slots else { continue }
            let assigned = candidate
            candidate += 1
            if assigned < 64 {
                usedMask |= UInt64(1) << assigned
            }
            let added = SlotFinger(id: finger.id, slot: assigned, location: finger.location)
            next.append(added)
            moved.append(added)
        }
    }
    return SlotStep(slotted: next, freed: freed, moved: moved)
}

private func isSlotTaken(
    _ slot: Int,
    usedMask: UInt64,
    slotted: [SlotFinger],
    next: [SlotFinger],
    fingers: [Finger]
) -> Bool {
    if slot < 64 {
        return (usedMask & (UInt64(1) << slot)) != 0
    }
    return next.contains { $0.slot == slot }
        || slotted.contains { entry in entry.slot == slot && fingers.contains { $0.id == entry.id } }
}

extension View {
    /// Lays a touch surface in `shape` over this view and reports its
    /// fingers on every landing, move and lift.
    func onFingers(_ shape: some Shape, _ onChange: @escaping @MainActor (FingerChange) -> Void) -> some View {
        overlay(FingerSurface(shape: shape, onChange: onChange))
    }
}

/// A control's touch surface: a view of UIKit's own over the control, in
/// its shape, handed each finger the moment it lands and every finger at
/// once, where a SwiftUI gesture waits on arbitration and can lose a finger.
private struct FingerSurface<Hit: Shape>: UIViewRepresentable {
    let shape: Hit
    let onChange: @MainActor (FingerChange) -> Void

    func makeUIView(context: Context) -> FingerSurfaceView {
        let view = FingerSurfaceView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: FingerSurfaceView, context: Context) {
        view.setHitPath { shape.path(in: $0) }
        view.onChange = onChange
    }
}

/// The surface's view: the fingers on it in a ledger, reported on every
/// change; a cancelled touch leaves without a lift, and a view leaving the
/// window drops its fingers unreported, the model having released the
/// screen's by then.
private final class FingerSurfaceView: UIView {
    typealias Ledger = FingerLedger<ObjectIdentifier>

    var onChange: @MainActor (FingerChange) -> Void = { _ in }
    private var buildHitPath: ((CGRect) -> Path)?
    private var cachedHitPath: Path?
    private var cachedHitBounds: CGRect = .null
    private var hitPathDirty = true
    private var ledger = Ledger()
    private var orderedScratch: [UITouch] = []
    private var liftsScratch: [FingerLift] = []

    func setHitPath(_ builder: @escaping (CGRect) -> Path) {
        buildHitPath = builder
        hitPathDirty = true
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let buildHitPath else { return true }
        if hitPathDirty || cachedHitBounds != bounds {
            cachedHitPath = buildHitPath(bounds)
            cachedHitBounds = bounds
            hitPathDirty = false
        }
        return cachedHitPath?.contains(point) ?? true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        forEachInOrder(touches) { touch in
            ledger.landInPlace(ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp)
        }
        report(lifts: [])
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        forEachInOrder(touches) { touch in
            ledger.moveInPlace(ObjectIdentifier(touch), to: touch.location(in: self))
        }
        report(lifts: [])
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        liftsScratch.removeAll(keepingCapacity: true)
        forEachInOrder(touches) { touch in
            if let lift = ledger.liftInPlace(ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp) {
                liftsScratch.append(lift)
            }
        }
        report(lifts: liftsScratch)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        forEachInOrder(touches) { touch in
            ledger.cancelInPlace(ObjectIdentifier(touch))
        }
        report(lifts: [])
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            ledger = Ledger()
        }
    }

    private func forEachInOrder(_ touches: Set<UITouch>, _ body: (UITouch) -> Void) {
        if touches.count <= 1 {
            if let only = touches.first {
                body(only)
            }
            return
        }
        orderedScratch.removeAll(keepingCapacity: true)
        defer { orderedScratch.removeAll(keepingCapacity: true) }
        orderedScratch.append(contentsOf: touches)
        orderedScratch.sort { $0.timestamp < $1.timestamp }
        for touch in orderedScratch {
            body(touch)
        }
    }

    private func report(lifts: [FingerLift]) {
        onChange(FingerChange(fingers: ledger.fingers, lifts: lifts, size: bounds.size))
    }
}
