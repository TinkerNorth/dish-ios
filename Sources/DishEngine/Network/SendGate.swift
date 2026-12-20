// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation
import Synchronization

/// The satellite session's send gate: a priority-inheriting unfair lock
/// (`Synchronization.Mutex`) one sender holds at a time for the satellite's
/// counter-order rule. Uncontended sends take a single atomic fast path in
/// userspace; contended sends sleep in the kernel with XNU priority
/// inheritance instead of spinning on `sched_yield()`.
package final class SendGate: Sendable {
    private let mutex = Mutex(())

    package init() {}

    /// Whether a sender holds it now; a snapshot, for the tests.
    var isTaken: Bool {
        mutex.withLockIfAvailable { _ in false } ?? true
    }

    func hold<T>(_ body: () throws -> T) rethrows -> T {
        try mutex.withLock { _ in try body() }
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
/// into one word with a presence bit, so a sender reads it whole under the
/// gate.
struct SendTarget: Equatable {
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
