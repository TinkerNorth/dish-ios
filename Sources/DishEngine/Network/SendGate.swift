// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation
import Synchronization

/// Bounded lock-free Vyukov MPSC ring carrying pre-framed Satellite uplink
/// inner packets (`msgType(2 BE) | msgLen(2 BE) | payload`) from hot input,
/// Steam BLE, heartbeat, and main threads to `SatelliteClient`'s single
/// dedicated `.userInteractive` UDP sender thread.
///
/// Uses flat preallocated POD slot headers (`UnsafeMutablePointer<SlotHeader>`)
/// and 64-byte cache-line padded producer/consumer cursors so producers and the
/// sender thread incur ZERO locks, ZERO heap allocations, ZERO ARC traffic, and
/// ZERO false sharing. Sequence handoff uses `.sequentiallyConsistent` ordering
/// to close Dekker StoreLoad lost wakeups against `senderSleeping`.
package final class OutboundTxRing: Sendable {
    package static let capacity = 2048
    package static let maxInnerBytes = ProtocolConstants.innerHeaderSize + ProtocolConstants.udpMaxInnerPayloadBytes
    private static let mask = capacity - 1
    private static let cacheLineBytes = 128

    private struct SlotHeader: ~Copyable {
        let sequence: Atomic<Int>
        var msgType: UInt16
        var innerCount: Int

        init(index: Int) {
            sequence = Atomic<Int>(index)
            msgType = 0
            innerCount = 0
        }
    }

    /// Flat preallocated `SlotHeader` array (`capacity` entries), stored as
    /// bitPattern for strict Swift 6 `Sendable` without unchecked concurrency.
    private let headersAddress: Int
    /// Contiguous preallocated payload slab (`capacity * maxInnerBytes` bytes).
    private let slabAddress: Int
    /// 64-byte cache-line padded atomic counters:
    /// line 0 = `enqueuePos`, line 1 = `dequeuePos`, line 2 = `dropped`.
    private let countersAddress: Int

    package init() {
        let headersPtr = UnsafeMutablePointer<SlotHeader>.allocate(capacity: Self.capacity)
        var idx = 0
        while idx < Self.capacity {
            headersPtr.advanced(by: idx).initialize(to: SlotHeader(index: idx))
            idx += 1
        }
        headersAddress = Int(bitPattern: headersPtr)

        let totalBytes = Self.capacity * Self.maxInnerBytes
        let ptr = UnsafeMutableRawPointer.allocate(byteCount: totalBytes, alignment: Self.cacheLineBytes)
        ptr.initializeMemory(as: UInt8.self, repeating: 0, count: totalBytes)
        slabAddress = Int(bitPattern: ptr)

        let countersPtr = UnsafeMutableRawPointer.allocate(byteCount: Self.cacheLineBytes * 3, alignment: Self.cacheLineBytes)
        countersPtr.assumingMemoryBound(to: Atomic<Int>.self).initialize(to: Atomic<Int>(0))
        countersPtr.advanced(by: Self.cacheLineBytes).assumingMemoryBound(to: Atomic<Int>.self).initialize(to: Atomic<Int>(0))
        countersPtr.advanced(by: Self.cacheLineBytes * 2).assumingMemoryBound(to: Atomic<Int>.self).initialize(to: Atomic<Int>(0))
        countersAddress = Int(bitPattern: countersPtr)
    }

    deinit {
        if let headersPtr = UnsafeMutablePointer<SlotHeader>(bitPattern: headersAddress) {
            headersPtr.deinitialize(count: Self.capacity)
            headersPtr.deallocate()
        }
        if let ptr = UnsafeMutableRawPointer(bitPattern: slabAddress) {
            ptr.deallocate()
        }
        if let countersPtr = UnsafeMutableRawPointer(bitPattern: countersAddress) {
            countersPtr.assumingMemoryBound(to: Atomic<Int>.self).deinitialize(count: 1)
            countersPtr.advanced(by: Self.cacheLineBytes).assumingMemoryBound(to: Atomic<Int>.self).deinitialize(count: 1)
            countersPtr.advanced(by: Self.cacheLineBytes * 2).assumingMemoryBound(to: Atomic<Int>.self).deinitialize(count: 1)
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

    private var droppedPtr: UnsafeMutablePointer<Atomic<Int>>? {
        UnsafeMutableRawPointer(bitPattern: countersAddress)?
            .advanced(by: Self.cacheLineBytes * 2)
            .assumingMemoryBound(to: Atomic<Int>.self)
    }

    /// Monotonic count of packets accepted into the ring.
    package var enqueuedCount: Int {
        enqueuePosPtr?.pointee.load(ordering: .acquiring) ?? 0
    }

    /// Monotonic count of packets drained by the single consumer.
    package var dequeuedCount: Int {
        dequeuePosPtr?.pointee.load(ordering: .acquiring) ?? 0
    }

    /// Count of packets dropped because the ring was full.
    package var droppedCount: Int {
        droppedPtr?.pointee.load(ordering: .relaxed) ?? 0
    }

    /// True if at least one slot is ready for the consumer to drain.
    /// Uses `.sequentiallyConsistent` load for Dekker ordering with `senderSleeping`.
    package var hasPending: Bool {
        guard let headers = UnsafeMutablePointer<SlotHeader>(bitPattern: headersAddress),
              let deqPtr = dequeuePosPtr else { return false }
        let pos = deqPtr.pointee.load(ordering: .relaxed)
        return headers[pos & Self.mask].sequence.load(ordering: .sequentiallyConsistent) == (pos &+ 1)
    }

    /// Lock-free, zero-allocation MPSC enqueue writing the inner header and
    /// caller-encoded payload directly into the claimed slab slot.
    @discardableResult
    package func enqueue(
        msgType: UInt16,
        payloadCount: Int,
        encode: (UnsafeMutableRawBufferPointer) -> Void
    ) -> Bool {
        let innerCount = ProtocolConstants.innerHeaderSize + payloadCount
        guard innerCount <= Self.maxInnerBytes,
              let headers = UnsafeMutablePointer<SlotHeader>(bitPattern: headersAddress),
              let slabBase = UnsafeMutableRawPointer(bitPattern: slabAddress),
              let enqPtr = enqueuePosPtr else { return false }
        var pos = enqPtr.pointee.load(ordering: .relaxed)
        while true {
            let slotIdx = pos & Self.mask
            let seq = headers[slotIdx].sequence.load(ordering: .acquiring)
            let diff = seq &- pos
            if diff == 0 {
                let (exchanged, next) = enqPtr.pointee.compareExchange(
                    expected: pos,
                    desired: pos &+ 1,
                    ordering: .relaxed
                )
                if exchanged {
                    let innerPtr = slabBase.advanced(by: slotIdx * Self.maxInnerBytes)
                    let inner = UnsafeMutableRawBufferPointer(start: innerPtr, count: innerCount)
                    PacketCodec.writeInnerHeader(msgType: msgType, payloadCount: payloadCount, into: inner)
                    encode(UnsafeMutableRawBufferPointer(rebasing: inner[ProtocolConstants.innerHeaderSize...]))
                    headers[slotIdx].msgType = msgType
                    headers[slotIdx].innerCount = innerCount
                    headers[slotIdx].sequence.store(pos &+ 1, ordering: .sequentiallyConsistent)
                    return true
                }
                pos = next
            } else if diff < 0 {
                droppedPtr?.pointee.wrappingAdd(1, ordering: .relaxed)
                return false
            } else {
                pos = enqPtr.pointee.load(ordering: .relaxed)
            }
        }
    }

    /// Single-consumer wait-free dequeue. Invokes `body` with the slot's
    /// pre-framed inner bytes and recycles the slot immediately afterward.
    @discardableResult
    package func dequeue(_ body: (_ msgType: UInt16, _ inner: UnsafeRawBufferPointer) -> Void) -> Bool {
        guard let headers = UnsafeMutablePointer<SlotHeader>(bitPattern: headersAddress),
              let slabBase = UnsafeRawPointer(bitPattern: slabAddress),
              let deqPtr = dequeuePosPtr else { return false }
        let pos = deqPtr.pointee.load(ordering: .relaxed)
        let slotIdx = pos & Self.mask
        let seq = headers[slotIdx].sequence.load(ordering: .acquiring)
        guard seq == (pos &+ 1) else { return false }
        let msgType = headers[slotIdx].msgType
        let innerCount = headers[slotIdx].innerCount
        let inner = UnsafeRawBufferPointer(start: slabBase.advanced(by: slotIdx * Self.maxInnerBytes), count: innerCount)
        body(msgType, inner)
        deqPtr.pointee.store(pos &+ 1, ordering: .releasing)
        headers[slotIdx].sequence.store(pos &+ Self.capacity, ordering: .releasing)
        return true
    }

    /// Discards all queued entries on teardown (single-consumer side only).
    package func drainAndDiscard() {
        while dequeue({ _, _ in }) {}
    }
}

/// The key and token one session PUT installed, as one object, so a re-key
/// swaps both at once.
final class SessionGeneration: Sendable {
    let key: SymmetricKey
    let token: UInt32

    init(key: SymmetricKey, token: UInt32) {
        self.key = key
        self.token = token
    }
}

/// `sendto`'s shape, so a test can stand in for the socket.
package typealias SocketSend = @Sendable (
    _ fd: Int32,
    _ bytes: UnsafeRawPointer?,
    _ count: Int,
    _ flags: Int32,
    _ address: UnsafePointer<sockaddr>?,
    _ addressLength: socklen_t
) -> Int

/// The socket's own `sendto`.
package func systemSend(
    _ fd: Int32,
    _ bytes: UnsafeRawPointer?,
    _ count: Int,
    _ flags: Int32,
    _ address: UnsafePointer<sockaddr>?,
    _ addressLength: socklen_t
) -> Int {
    Darwin.sendto(fd, bytes, count, flags, address, addressLength)
}

/// Where the socket sends, an IPv4 address and port in network order packed
/// into one word with a presence bit.
struct SendTarget: Equatable, Sendable {
    private static let present: Int64 = 1 << 48

    let address: UInt32
    let port: UInt16

    init(address: UInt32, port: UInt16) {
        self.address = address
        self.port = port
    }

    /// Nil for the empty word.
    init?(packed word: Int64) {
        guard word & Self.present != 0 else { return nil }
        self.init(address: UInt32(truncatingIfNeeded: word), port: UInt16(truncatingIfNeeded: word >> 32))
    }

    var packed: Int64 {
        Self.present | Int64(port) << 32 | Int64(address)
    }

    var sockaddr: sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port
        addr.sin_addr = in_addr(s_addr: address)
        return addr
    }

    /// Fast non-blocking parse for IPv4 literals (`inet_pton` in userspace).
    static func parseIPv4(host: String, udpPort: UInt16) -> SendTarget? {
        var address = in_addr()
        guard host.withCString({ inet_pton(AF_INET, $0, &address) }) == 1 else { return nil }
        return SendTarget(address: address.s_addr, port: udpPort.bigEndian)
    }

    /// `host` as an IPv4 literal or resolved IPv4 hostname and `udpPort`, both
    /// in network order; nil when resolution fails. Called off the hot path.
    static func resolve(host: String, udpPort: UInt16) -> SendTarget? {
        if let literal = parseIPv4(host: host, udpPort: udpPort) {
            return literal
        }
        return resolveHostname(host: host, udpPort: udpPort)
    }

    /// Non-blocking async resolution for `@MainActor` callers: parses IPv4 literals
    /// inline without spawning a task, and offloads blocking `getaddrinfo()` DNS
    /// lookups onto a detached `.userInitiated` task.
    static func resolveAsync(host: String, udpPort: UInt16) async -> SendTarget? {
        if let literal = parseIPv4(host: host, udpPort: udpPort) {
            return literal
        }
        return await Task.detached(priority: .userInitiated) {
            resolveHostname(host: host, udpPort: udpPort)
        }.value
    }

    private static func resolveHostname(host: String, udpPort: UInt16) -> SendTarget? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard host.withCString({ getaddrinfo($0, nil, &hints, &result) }) == 0, let first = result else {
            return nil
        }
        defer { freeaddrinfo(result) }
        guard let addr = first.pointee.ai_addr else { return nil }
        let ipv4 = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
        return SendTarget(address: ipv4.s_addr, port: udpPort.bigEndian)
    }
}
