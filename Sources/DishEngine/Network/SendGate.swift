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
/// Producers take ZERO locks, perform ZERO heap allocations, and never enter
/// `SessionCrypto.seal` or `Darwin.sendto`; if the ring is full, loss-safe
/// uplink packets drop immediately without stalling callers.
package final class OutboundTxRing: Sendable {
    package static let capacity = 4096
    package static let maxInnerBytes = 128
    private static let mask = capacity - 1

    private final class Slot: Sendable {
        let sequence: Atomic<Int>
        let msgType = Atomic<UInt16>(0)
        let innerCount = Atomic<Int>(0)
        let offset: Int

        init(index: Int) {
            sequence = Atomic<Int>(index)
            offset = index * OutboundTxRing.maxInnerBytes
        }
    }

    private let slots: [Slot]
    /// Contiguous preallocated slab (`capacity * maxInnerBytes` bytes), stored
    /// as an integer bitPattern for strict Swift 6 `Sendable` without unchecked
    /// concurrency.
    private let slabAddress: Int
    private let enqueuePos = Atomic<Int>(0)
    private let dequeuePos = Atomic<Int>(0)
    private let dropped = Atomic<Int>(0)

    package init() {
        slots = (0 ..< Self.capacity).map(Slot.init)
        let totalBytes = Self.capacity * Self.maxInnerBytes
        let ptr = UnsafeMutableRawPointer.allocate(byteCount: totalBytes, alignment: 64)
        ptr.initializeMemory(as: UInt8.self, repeating: 0, count: totalBytes)
        slabAddress = Int(bitPattern: ptr)
    }

    deinit {
        if let ptr = UnsafeMutableRawPointer(bitPattern: slabAddress) {
            ptr.deallocate()
        }
    }

    /// Monotonic count of packets accepted into the ring.
    package var enqueuedCount: Int {
        enqueuePos.load(ordering: .acquiring)
    }

    /// Monotonic count of packets drained by the single consumer.
    package var dequeuedCount: Int {
        dequeuePos.load(ordering: .acquiring)
    }

    /// Count of packets dropped because the ring was full.
    package var droppedCount: Int {
        dropped.load(ordering: .relaxed)
    }

    /// True if at least one slot is ready for the consumer to drain.
    package var hasPending: Bool {
        let pos = dequeuePos.load(ordering: .relaxed)
        let slot = slots[pos & Self.mask]
        return slot.sequence.load(ordering: .acquiring) == (pos &+ 1)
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
              let slabBase = UnsafeMutableRawPointer(bitPattern: slabAddress) else { return false }
        var pos = enqueuePos.load(ordering: .relaxed)
        while true {
            let slot = slots[pos & Self.mask]
            let seq = slot.sequence.load(ordering: .acquiring)
            let diff = seq &- pos
            if diff == 0 {
                let (exchanged, next) = enqueuePos.compareExchange(
                    expected: pos,
                    desired: pos &+ 1,
                    ordering: .relaxed
                )
                if exchanged {
                    let innerPtr = slabBase.advanced(by: slot.offset)
                    let inner = UnsafeMutableRawBufferPointer(start: innerPtr, count: innerCount)
                    PacketCodec.writeInnerHeader(msgType: msgType, payloadCount: payloadCount, into: inner)
                    encode(UnsafeMutableRawBufferPointer(rebasing: inner[ProtocolConstants.innerHeaderSize...]))
                    slot.msgType.store(msgType, ordering: .relaxed)
                    slot.innerCount.store(innerCount, ordering: .relaxed)
                    slot.sequence.store(pos &+ 1, ordering: .releasing)
                    return true
                }
                pos = next
            } else if diff < 0 {
                dropped.wrappingAdd(1, ordering: .relaxed)
                return false
            } else {
                pos = enqueuePos.load(ordering: .relaxed)
            }
        }
    }

    /// Single-consumer wait-free dequeue. Invokes `body` with the slot's
    /// pre-framed inner bytes and recycles the slot immediately afterward.
    @discardableResult
    package func dequeue(_ body: (_ msgType: UInt16, _ inner: UnsafeRawBufferPointer) -> Void) -> Bool {
        let pos = dequeuePos.load(ordering: .relaxed)
        let slot = slots[pos & Self.mask]
        let seq = slot.sequence.load(ordering: .acquiring)
        guard seq == (pos &+ 1), let slabBase = UnsafeRawPointer(bitPattern: slabAddress) else { return false }
        let msgType = slot.msgType.load(ordering: .relaxed)
        let innerCount = slot.innerCount.load(ordering: .relaxed)
        let inner = UnsafeRawBufferPointer(start: slabBase.advanced(by: slot.offset), count: innerCount)
        body(msgType, inner)
        dequeuePos.store(pos &+ 1, ordering: .releasing)
        slot.sequence.store(pos &+ Self.capacity, ordering: .releasing)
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
