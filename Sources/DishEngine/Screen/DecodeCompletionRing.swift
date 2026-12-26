// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Synchronization

/// Lock-free 64-slot SPSC ring handing `DecodedVideoEvent`s from VideoToolbox's
/// async output callback back to the `mediaReceive` thread without taking any
/// lock on either side.
final class DecodeCompletionRing: Sendable {
    private static let capacity = 64
    private static let mask = 63

    private let storageAddress: Int
    private let writeIndex = Atomic<Int>(0)
    private let readIndex = Atomic<Int>(0)

    init() {
        let ptr = UnsafeMutablePointer<DecodedVideoEvent>.allocate(capacity: Self.capacity)
        ptr.initialize(
            repeating: DecodedVideoEvent(frame: 0, isKeyframe: false, arrivalUs: 0, decodeUs: 0, width: 0, height: 0, failed: false),
            count: Self.capacity
        )
        storageAddress = Int(bitPattern: ptr)
    }

    deinit {
        if let ptr = UnsafeMutablePointer<DecodedVideoEvent>(bitPattern: storageAddress) {
            ptr.deinitialize(count: Self.capacity)
            ptr.deallocate()
        }
    }

    /// Appends one decoded event from VideoToolbox's callback thread.
    /// Drops if full (64 frames in flight cannot happen under real-time decode).
    func push(_ event: DecodedVideoEvent) {
        guard let base = UnsafeMutablePointer<DecodedVideoEvent>(bitPattern: storageAddress) else { return }
        let write = writeIndex.load(ordering: .relaxed)
        let read = readIndex.load(ordering: .acquiring)
        guard write &- read < Self.capacity else { return }
        base[write & Self.mask] = event
        writeIndex.store(write &+ 1, ordering: .releasing)
    }

    /// Drains all queued decoded events on the `mediaReceive` thread.
    func drain(_ body: (DecodedVideoEvent) -> Void) {
        guard let base = UnsafeMutablePointer<DecodedVideoEvent>(bitPattern: storageAddress) else { return }
        var read = readIndex.load(ordering: .relaxed)
        let write = writeIndex.load(ordering: .acquiring)
        while read != write {
            body(base[read & Self.mask])
            read &+= 1
        }
        readIndex.store(read, ordering: .releasing)
    }
}
