// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Synchronization

/// Bounded lock-free Vyukov MPSC 64-slot ring handing `DecodedVideoEvent`s
/// from concurrent VideoToolbox async output callbacks back to the single
/// `mediaReceive` thread with 128-byte cache-line padding (Apple Silicon),
/// ZERO locks, and ZERO steady-state allocations.
final class DecodeCompletionRing: Sendable {
    private static let capacity = 64
    private static let mask = 63
    private static let cacheLineBytes = 128

    private struct Slot: ~Copyable {
        let sequence: Atomic<Int>
        var event: DecodedVideoEvent

        init(index: Int) {
            sequence = Atomic<Int>(index)
            event = DecodedVideoEvent(
                frame: 0,
                isKeyframe: false,
                arrivalUs: 0,
                decodeUs: 0,
                width: 0,
                height: 0,
                failed: false
            )
        }
    }

    private let slotsAddress: Int
    /// 128-byte cache-line padded cursors: line 0 = `enqueuePos`, line 1 = `dequeuePos`.
    private let countersAddress: Int

    init() {
        let ptr = UnsafeMutablePointer<Slot>.allocate(capacity: Self.capacity)
        var idx = 0
        while idx < Self.capacity {
            ptr.advanced(by: idx).initialize(to: Slot(index: idx))
            idx += 1
        }
        slotsAddress = Int(bitPattern: ptr)

        let countersPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Self.cacheLineBytes * 2,
            alignment: Self.cacheLineBytes
        )
        countersPtr.assumingMemoryBound(to: Atomic<Int>.self).initialize(to: Atomic<Int>(0))
        countersPtr.advanced(by: Self.cacheLineBytes)
            .assumingMemoryBound(to: Atomic<Int>.self)
            .initialize(to: Atomic<Int>(0))
        countersAddress = Int(bitPattern: countersPtr)
    }

    deinit {
        if let ptr = UnsafeMutablePointer<Slot>(bitPattern: slotsAddress) {
            ptr.deinitialize(count: Self.capacity)
            ptr.deallocate()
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

    /// Lock-free MPSC append safe across concurrent VideoToolbox callbacks.
    /// Drops only if all 64 slots are simultaneously occupied.
    func push(_ event: DecodedVideoEvent) {
        guard let slots = UnsafeMutablePointer<Slot>(bitPattern: slotsAddress),
              let enqPtr = enqueuePosPtr else { return }
        var pos = enqPtr.pointee.load(ordering: .relaxed)
        while true {
            let idx = pos & Self.mask
            let seq = slots[idx].sequence.load(ordering: .acquiring)
            let diff = seq &- pos
            if diff == 0 {
                let (claimed, next) = enqPtr.pointee.compareExchange(
                    expected: pos,
                    desired: pos &+ 1,
                    ordering: .relaxed
                )
                if claimed {
                    slots[idx].event = event
                    slots[idx].sequence.store(pos &+ 1, ordering: .releasing)
                    return
                }
                pos = next
            } else if diff < 0 {
                return
            } else {
                pos = enqPtr.pointee.load(ordering: .relaxed)
            }
        }
    }

    /// Wait-free single-consumer drain on `ThreadRole.mediaReceive`.
    func drain(_ body: (DecodedVideoEvent) -> Void) {
        guard let slots = UnsafeMutablePointer<Slot>(bitPattern: slotsAddress),
              let deqPtr = dequeuePosPtr else { return }
        var pos = deqPtr.pointee.load(ordering: .relaxed)
        while true {
            let idx = pos & Self.mask
            let seq = slots[idx].sequence.load(ordering: .acquiring)
            guard seq == (pos &+ 1) else { break }
            let event = slots[idx].event
            deqPtr.pointee.store(pos &+ 1, ordering: .releasing)
            slots[idx].sequence.store(pos &+ Self.capacity, ordering: .releasing)
            body(event)
            pos &+= 1
        }
    }
}
