// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import Foundation
import Synchronization

/// Hands the newest object from the threads that post to the one thread that
/// reads it, without a lock. A post replaces, and releases, an object the
/// reader has not taken; a take moves the newest one out, so each object is
/// owned by the slot or by the reader and never by both. The reader's check
/// for mail is one relaxed load.
package final class Mailbox<Value: AnyObject & Sendable>: Sendable {
    private let slot = Atomic<Int64>(0)

    package init() {}

    deinit {
        releaseObject(slot.exchange(0, ordering: .acquiringAndReleasing), as: Value.self)
    }

    /// True when the box was empty, so nothing the reader had not taken was
    /// replaced.
    @discardableResult
    package func post(_ value: Value) -> Bool {
        let replaced = slot.exchange(retainedBits(value), ordering: .acquiringAndReleasing)
        releaseObject(replaced, as: Value.self)
        return replaced == 0
    }

    package var hasMail: Bool {
        slot.load(ordering: .relaxed) != 0
    }

    /// The newest object posted since the last take, or nil.
    package func take() -> Value? {
        guard hasMail, let raw = UnsafeRawPointer(bitPattern: Int(slot.exchange(0, ordering: .acquiringAndReleasing))) else { return nil }
        return Unmanaged<Value>.fromOpaque(raw).takeRetainedValue()
    }
}

/// The one object a reader thread keeps after taking it from a mailbox. Only
/// that thread replaces it, so its reads borrow it without a retain race;
/// it is released when replaced and when the holder goes.
package final class ReaderHeld<Value: AnyObject & Sendable>: Sendable {
    private let slot = Atomic<Int64>(0)

    package init() {}

    deinit {
        releaseObject(slot.exchange(0, ordering: .acquiringAndReleasing), as: Value.self)
    }

    /// The reader's own replace; the previous object is released.
    package func replace(with value: Value) {
        releaseObject(slot.exchange(retainedBits(value), ordering: .acquiringAndReleasing), as: Value.self)
    }

    /// What the reader holds, read on the reader's thread.
    package var current: Value? {
        guard let raw = UnsafeRawPointer(bitPattern: Int(slot.load(ordering: .relaxed))) else { return nil }
        return Unmanaged<Value>.fromOpaque(raw).takeUnretainedValue()
    }
}

/// Multi-reader wait-free object cell backed by 64 split-refcount slots.
///
/// Any number of concurrent hot threads call `withValue` with ZERO locks, ZERO
/// heap allocations, and ZERO ARC traffic; cold writers swap snapshots under a
/// cold writer lock and defer releasing retired objects until every reader that
/// entered the retiring slot has completed, eliminating use-after-free.
package final class WaitFreeBox<Value: AnyObject & Sendable>: Sendable {
    private static var slotCount: Int {
        64
    }

    private static var indexMask: UInt64 {
        63
    }

    private static var countShift: UInt64 {
        6
    }

    private static var countStep: UInt64 {
        1 << countShift
    }

    private struct Slot: ~Copyable {
        let ptr: Atomic<Int>
        let completed: Atomic<Int>

        init() {
            ptr = Atomic<Int>(0)
            completed = Atomic<Int>(0)
        }
    }

    private struct WriterState: Sendable {
        var freeMask: UInt64 = ~UInt64(1)
        var retired: [Int: Int] = [:]
    }

    private let slotsAddress: Int
    private let head = Atomic<UInt64>(0)
    private let writerLock: TrackedLock<WriterState>

    package init(_ initial: Value? = nil, name: StaticString = "util.waitFreeBox") {
        let ptr = UnsafeMutablePointer<Slot>.allocate(capacity: Self.slotCount)
        var idx = 0
        while idx < Self.slotCount {
            ptr.advanced(by: idx).initialize(to: Slot())
            idx += 1
        }
        if let initial {
            ptr[0].ptr.store(Int(retainedBits(initial)), ordering: .releasing)
        }
        slotsAddress = Int(bitPattern: ptr)
        writerLock = TrackedLock(WriterState(), name)
    }

    deinit {
        if let slots = UnsafeMutablePointer<Slot>(bitPattern: slotsAddress) {
            var idx = 0
            while idx < Self.slotCount {
                let bits = slots[idx].ptr.exchange(0, ordering: .acquiringAndReleasing)
                releaseObject(Int64(bits), as: Value.self)
                idx += 1
            }
            slots.deinitialize(count: Self.slotCount)
            slots.deallocate()
        }
    }

    /// Wait-free multi-reader borrow of the current snapshot.
    package func withValue<Result>(_ body: (Value?) -> Result) -> Result {
        guard let slots = UnsafeMutablePointer<Slot>(bitPattern: slotsAddress) else { return body(nil) }
        let token = head.wrappingAdd(Self.countStep, ordering: .acquiring).oldValue
        let idx = Int(token & Self.indexMask)
        let bits = slots[idx].ptr.load(ordering: .acquiring)
        let value: Value? = if let raw = UnsafeRawPointer(bitPattern: bits) {
            Unmanaged<Value>.fromOpaque(raw).takeUnretainedValue()
        } else {
            nil
        }
        defer {
            slots[idx].completed.wrappingAdd(1, ordering: .releasing)
        }
        return body(value)
    }

    /// Cold writer swap: installs `newValue` and reclaims retired slots whose
    /// in-flight readers have all completed.
    package func store(_ newValue: Value?) {
        guard let slots = UnsafeMutablePointer<Slot>(bitPattern: slotsAddress) else { return }
        let newBits = newValue.map { Int(retainedBits($0)) } ?? 0
        while true {
            let installed = writerLock.withLock { state -> Bool in
                Self.reclaimRetired(slots: slots, state: &state)
                guard state.freeMask != 0 else { return false }
                let nextIdx = state.freeMask.trailingZeroBitCount
                state.freeMask &= ~(UInt64(1) << nextIdx)
                slots[nextIdx].completed.store(0, ordering: .relaxed)
                slots[nextIdx].ptr.store(newBits, ordering: .releasing)
                let prev = head.exchange(UInt64(nextIdx), ordering: .acquiringAndReleasing)
                let prevIdx = Int(prev & Self.indexMask)
                let expected = Int(prev >> Self.countShift)
                if slots[prevIdx].completed.load(ordering: .acquiring) == expected {
                    let oldBits = slots[prevIdx].ptr.exchange(0, ordering: .acquiringAndReleasing)
                    releaseObject(Int64(oldBits), as: Value.self)
                    slots[prevIdx].completed.store(0, ordering: .relaxed)
                    state.freeMask |= (UInt64(1) << prevIdx)
                } else {
                    state.retired[prevIdx] = expected
                }
                return true
            }
            if installed {
                return
            }
            blockingRegion("util.waitFreeBoxReclaim")
            usleep(100)
        }
    }

    private static func reclaimRetired(slots: UnsafeMutablePointer<Slot>, state: inout WriterState) {
        guard !state.retired.isEmpty else { return }
        var finished: [Int] = []
        for (slotIdx, expected) in state.retired
            where slots[slotIdx].completed.load(ordering: .acquiring) == expected
        {
            let oldBits = slots[slotIdx].ptr.exchange(0, ordering: .acquiringAndReleasing)
            releaseObject(Int64(oldBits), as: Value.self)
            slots[slotIdx].completed.store(0, ordering: .relaxed)
            state.freeMask |= (UInt64(1) << slotIdx)
            finished.append(slotIdx)
        }
        for slotIdx in finished {
            state.retired.removeValue(forKey: slotIdx)
        }
    }
}

/// Bounded lock-free Vyukov MPSC ring carrying reference-counted `Sendable`
/// control items from any thread to a single consumer without dropping items.
package final class LockFreeObjectRing<Value: AnyObject & Sendable>: Sendable {
    private static var cacheLineBytes: Int {
        128
    }

    private struct Slot: ~Copyable {
        let sequence: Atomic<Int>
        var ptr: Int

        init(index: Int) {
            sequence = Atomic<Int>(index)
            ptr = 0
        }
    }

    private let capacity: Int
    private let mask: Int
    private let slotsAddress: Int
    private let countersAddress: Int

    package init(capacity: Int = 64) {
        var powerOfTwo = 1
        while powerOfTwo < max(capacity, 2) {
            powerOfTwo <<= 1
        }
        self.capacity = powerOfTwo
        mask = powerOfTwo - 1
        let slotsPtr = UnsafeMutablePointer<Slot>.allocate(capacity: powerOfTwo)
        var idx = 0
        while idx < powerOfTwo {
            slotsPtr.advanced(by: idx).initialize(to: Slot(index: idx))
            idx += 1
        }
        slotsAddress = Int(bitPattern: slotsPtr)

        let countersPtr = UnsafeMutableRawPointer.allocate(byteCount: Self.cacheLineBytes * 2, alignment: Self.cacheLineBytes)
        countersPtr.assumingMemoryBound(to: Atomic<Int>.self).initialize(to: Atomic<Int>(0))
        countersPtr.advanced(by: Self.cacheLineBytes).assumingMemoryBound(to: Atomic<Int>.self).initialize(to: Atomic<Int>(0))
        countersAddress = Int(bitPattern: countersPtr)
    }

    deinit {
        while dequeue() != nil {}
        if let slotsPtr = UnsafeMutablePointer<Slot>(bitPattern: slotsAddress) {
            slotsPtr.deinitialize(count: capacity)
            slotsPtr.deallocate()
        }
        if let countersPtr = UnsafeMutableRawPointer(bitPattern: countersAddress) {
            countersPtr.assumingMemoryBound(to: Atomic<Int>.self).deinitialize(count: 1)
            countersPtr.advanced(by: Self.cacheLineBytes).assumingMemoryBound(to: Atomic<Int>.self).deinitialize(count: 1)
            countersPtr.deallocate()
        }
    }

    private var enqueuePosPtr: UnsafeMutablePointer<Atomic<Int>>? {
        UnsafeMutableRawPointer(bitPattern: countersAddress)?.assumingMemoryBound(to: Atomic<Int>.self)
    }

    private var dequeuePosPtr: UnsafeMutablePointer<Atomic<Int>>? {
        UnsafeMutableRawPointer(bitPattern: countersAddress)?
            .advanced(by: Self.cacheLineBytes)
            .assumingMemoryBound(to: Atomic<Int>.self)
    }

    package var hasPending: Bool {
        guard let slots = UnsafeMutablePointer<Slot>(bitPattern: slotsAddress),
              let deqPtr = dequeuePosPtr else { return false }
        let pos = deqPtr.pointee.load(ordering: .relaxed)
        return slots[pos & mask].sequence.load(ordering: .sequentiallyConsistent) == (pos &+ 1)
    }

    @discardableResult
    package func enqueue(_ value: Value) -> Bool {
        guard let slots = UnsafeMutablePointer<Slot>(bitPattern: slotsAddress),
              let enqPtr = enqueuePosPtr else { return false }
        var pos = enqPtr.pointee.load(ordering: .relaxed)
        while true {
            let idx = pos & mask
            let seq = slots[idx].sequence.load(ordering: .acquiring)
            let diff = seq &- pos
            if diff == 0 {
                let (exchanged, next) = enqPtr.pointee.compareExchange(
                    expected: pos,
                    desired: pos &+ 1,
                    ordering: .relaxed
                )
                if exchanged {
                    slots[idx].ptr = Int(retainedBits(value))
                    slots[idx].sequence.store(pos &+ 1, ordering: .sequentiallyConsistent)
                    return true
                }
                pos = next
            } else if diff < 0 {
                return false
            } else {
                pos = enqPtr.pointee.load(ordering: .relaxed)
            }
        }
    }

    package func dequeue() -> Value? {
        guard let slots = UnsafeMutablePointer<Slot>(bitPattern: slotsAddress),
              let deqPtr = dequeuePosPtr else { return nil }
        let pos = deqPtr.pointee.load(ordering: .relaxed)
        let idx = pos & mask
        let seq = slots[idx].sequence.load(ordering: .acquiring)
        guard seq == (pos &+ 1) else { return nil }
        let bits = slots[idx].ptr
        slots[idx].ptr = 0
        deqPtr.pointee.store(pos &+ 1, ordering: .releasing)
        slots[idx].sequence.store(pos &+ capacity, ordering: .releasing)
        guard let raw = UnsafeRawPointer(bitPattern: bits) else { return nil }
        return Unmanaged<Value>.fromOpaque(raw).takeRetainedValue()
    }
}

/// An object retained once and packed into a word.
private func retainedBits(_ value: some AnyObject) -> Int64 {
    Int64(Int(bitPattern: Unmanaged.passRetained(value).toOpaque()))
}

/// Releases the object a word holds; zero holds none.
private func releaseObject<Value: AnyObject>(_ bits: Int64, as _: Value.Type) {
    guard let raw = UnsafeRawPointer(bitPattern: Int(bits)) else { return }
    Unmanaged<Value>.fromOpaque(raw).release()
}
