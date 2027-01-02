// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import Foundation
import Synchronization
@testable import DishCore

/// A socket call a loopback peer could not make.
struct BenchLoopbackSocketError: Error, Equatable, Sendable {
    let call: String
    let code: Int32
}

/// A UDP socket on `127.0.0.1`, on an ephemeral port, whose receive times out
/// after 50 ms so the reader thread observes stop promptly.
struct BenchLoopbackSocket {
    private static let receiveTimeout = timeval(tv_sec: 0, tv_usec: 50000)
    private static let receiveBufferBytes: Int32 = 4 << 20

    let fd: Int32
    let port: UInt16

    init() throws {
        let fd = try Self.boundSocket()
        do {
            port = try Self.boundPort(fd)
        } catch {
            close(fd)
            throw error
        }
        self.fd = fd
    }

    private static func boundSocket() throws -> Int32 {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw BenchLoopbackSocketError(call: "socket", code: Darwin.errno) }
        var timeout = receiveTimeout
        guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            close(fd)
            throw BenchLoopbackSocketError(call: "setsockopt", code: Darwin.errno)
        }
        var bufferBytes = receiveBufferBytes
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &bufferBytes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        let parsed = inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard parsed == 1, bound == 0 else {
            close(fd)
            throw BenchLoopbackSocketError(call: "bind", code: Darwin.errno)
        }
        return fd
    }

    private static func boundPort(_ fd: Int32) throws -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        guard named == 0 else { throw BenchLoopbackSocketError(call: "getsockname", code: Darwin.errno) }
        return UInt16(bigEndian: address.sin_port)
    }
}

/// A real loopback Satellite UDP peer on one socket and one thread: opens
/// every encrypted uplink datagram with the session key, stamps its arrival
/// immediately after decrypt, answers heartbeats with enriched acks, and sends
/// encrypted rumble and light-bar commands back to the client's address.
/// Uses untracked `Mutex` so the peer never perturbs `LOCK_STATS`.
final class BenchLoopbackSatellite: Sendable {
    struct Arrival: Equatable, Sendable {
        let msgType: UInt16
        let controllerIndex: UInt8
        let rx: Int16
        let ry: Int16
        let ns: UInt64
    }

    private struct ArrivalState: Sendable {
        let capacity: Int
        var items: [Arrival] = []

        init(capacity: Int) {
            self.capacity = capacity
            items.reserveCapacity(capacity)
        }

        mutating func keep(_ arrival: Arrival) {
            guard items.count < capacity else { return }
            items.append(arrival)
        }
    }

    private struct DownlinkState: Sendable {
        var counter: UInt32 = 0
        var client: sockaddr_in?
        var delivered = 0
    }

    private static let ackPayload = Data([1, 1, 0, 0, 0, 1])
    private static let rxOffset = 9
    private static let ryOffset = 11

    let port: UInt16
    let token: UInt32
    let key: SymmetricKey
    private let fd: Int32
    private let running = Atomic<Bool>(false)
    private let finished = DispatchSemaphore(value: 0)
    private let arrivals: Mutex<ArrivalState>
    private let downlink = Mutex(DownlinkState())

    init(capacity: Int) throws {
        let socket = try BenchLoopbackSocket()
        port = socket.port
        fd = socket.fd
        token = UInt32.random(in: 1 ... UInt32.max)
        key = SymmetricKey(size: .bits256)
        arrivals = Mutex(ArrivalState(capacity: capacity))
    }

    deinit {
        stop()
        close(fd)
    }

    var hasLearnedClient: Bool {
        downlink.withLock { $0.client != nil }
    }

    var downlinkSent: Int {
        downlink.withLock { $0.delivered }
    }

    func start() {
        guard !running.exchange(true, ordering: .acquiringAndReleasing) else { return }
        let thread = Thread { [self] in
            receiveLoop()
            finished.signal()
        }
        thread.name = "BenchLoopbackSatellite"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        guard running.exchange(false, ordering: .acquiringAndReleasing) else { return }
        finished.wait()
    }

    func clear() {
        arrivals.withLock { $0.items.removeAll(keepingCapacity: true) }
    }

    func take() -> [Arrival] {
        arrivals.withLock { state in
            let taken = state.items
            state.items.removeAll(keepingCapacity: true)
            return taken
        }
    }

    func sendRumble(controllerIndex: UInt8, strong: UInt16, weak: UInt16, durationMs: UInt16) {
        let payload = Data([controllerIndex] + benchBigEndian16(strong) + benchBigEndian16(weak) + benchBigEndian16(durationMs))
        sendDownlink(msgType: ProtocolConstants.msgRumble, payload: payload)
    }

    func sendLightbar(controllerIndex: UInt8, red: UInt8, green: UInt8, blue: UInt8) {
        let payload = Data([controllerIndex, red, green, blue])
        sendDownlink(msgType: ProtocolConstants.msgLightbar, payload: payload)
    }

    private func receiveLoop() {
        var buffer = [UInt8](repeating: 0, count: ProtocolConstants.udpDatagramMaxBytes)
        while running.load(ordering: .acquiring) {
            var from = sockaddr_in()
            var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = buffer.withUnsafeMutableBytes { raw in
                withUnsafeMutablePointer(to: &from) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                        recvfrom(fd, raw.baseAddress, raw.count, 0, address, &fromLength)
                    }
                }
            }
            guard count > 0 else { continue }
            buffer.withUnsafeBytes { raw in
                receive(UnsafeRawBufferPointer(rebasing: raw[0 ..< count]), from: from)
            }
        }
    }

    private func receive(_ datagram: UnsafeRawBufferPointer, from address: sockaddr_in) {
        guard let header = PacketCodec.parseHeader(datagram), header.token == token else { return }
        let box = UnsafeRawBufferPointer(rebasing: datagram[ProtocolConstants.headerSize...])
        guard let plain = try? SessionCrypto.open(boxBytes: box, key: key, direction: .up, counter: header.counter, token: token),
              let inner = PacketCodec.parseInnerInPlace(plain) else { return }
        let arrivedNs = benchNow()
        downlink.withLock { state in
            if state.client == nil {
                state.client = address
            }
        }
        record(inner, at: arrivedNs)
        guard inner.msgType == ProtocolConstants.msgHeartbeat else { return }
        sendDownlink(msgType: ProtocolConstants.msgHeartbeatAck, payload: Self.ackPayload)
    }

    private func record(_ inner: PacketCodec.InnerMessage, at arrivedNs: UInt64) {
        let payload = inner.payload
        let carriesSticks = inner.msgType == ProtocolConstants.msgInput && payload.count >= ProtocolConstants.inputPayloadBytes
        let arrival = Arrival(
            msgType: inner.msgType,
            controllerIndex: payload.first ?? UInt8.max,
            rx: carriesSticks ? benchLittleEndian16(payload, at: Self.rxOffset) : 0,
            ry: carriesSticks ? benchLittleEndian16(payload, at: Self.ryOffset) : 0,
            ns: arrivedNs
        )
        arrivals.withLock { $0.keep(arrival) }
    }

    private func sendDownlink(msgType: UInt16, payload: Data) {
        downlink.withLock { state in
            guard var destination = state.client else { return }
            state.counter &+= 1
            let inner = PacketCodec.innerFrame(msgType: msgType, payload: payload)
            guard let box = try? SessionCrypto.seal(
                inner,
                key: key,
                direction: .down,
                counter: state.counter,
                token: token
            ) else { return }
            let datagram = PacketCodec.frame(token: token, counter: state.counter, box: box)
            let written = datagram.withUnsafeBytes { raw in
                withUnsafePointer(to: &destination) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                        sendto(fd, raw.baseAddress, raw.count, 0, address, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            if written == datagram.count {
                state.delivered += 1
            }
        }
    }
}

private func benchBigEndian16(_ value: UInt16) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
}

private func benchLittleEndian16(_ data: Data, at offset: Int) -> Int16 {
    let low = UInt16(data[data.startIndex + offset])
    let high = UInt16(data[data.startIndex + offset + 1]) << 8
    return Int16(bitPattern: low | high)
}
