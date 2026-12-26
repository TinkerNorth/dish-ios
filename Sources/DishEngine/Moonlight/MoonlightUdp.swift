// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The UDP under a Moonlight session: the control stream's socket, and the
// pings that keep the host's video and audio ports open. One long-lived
// socket per media stream, and it has to be: the host learns where to send
// from the source address of the ping and streams back to that socket, so a
// throwaway socket per ping tells it a new port every time. Whatever arrives
// on them is read and thrown away; an unread socket fills its buffer and
// starts dropping, which some stacks show the far end as a dead peer.

import Darwin
import DishCore
import Foundation
import Network
import Synchronization

/// The session's handler for the host's datagrams, as the mailbox carries it
/// to the receive queue.
final class DatagramHandlerBox: Sendable {
    let handle: @Sendable (Data) -> Void

    init(_ handle: @escaping @Sendable (Data) -> Void) {
        self.handle = handle
    }
}

/// Non-blocking connected BSD UDP socket to the host's control port,
/// delivering incoming datagrams on `ThreadRole.moonlightUdp` via a dispatch
/// read source and transmitting outbound datagrams directly via `MSG_DONTWAIT`
/// with ZERO per-packet `NWConnection` closure allocations and ZERO locks.
final class UdpControlTransport: MoonlightControlTransport, Sendable {
    private static let maxDatagramBytes = 2048

    private let address: String
    private let port: UInt16
    private let queue: DispatchQueue
    private let handlerMail = Mailbox<DatagramHandlerBox>()
    /// The receive queue's own: the handler it took from the mail.
    private let handler = ReaderHeld<DatagramHandlerBox>()
    private let fdWord = AtomicWord(-1)
    private let closing = AtomicBool(false)
    private let readSource = TrackedLock<(any DispatchSourceRead)?>(nil, "moonlight.udpLifecycle")

    init(
        address: String,
        port: UInt16,
        queue: DispatchQueue = ThreadRole.moonlightUdp.queue(label: "dish.moonlight.control-udp", qos: .userInteractive)
    ) {
        self.address = address
        self.port = port
        self.queue = queue
    }

    deinit {
        close()
    }

    func setOnDatagram(_ handle: @escaping @Sendable (Data) -> Void) {
        handlerMail.post(DatagramHandlerBox(handle))
    }

    /// Resolves the host address off-main and opens a connected non-blocking
    /// UDP socket; returns `false` if resolution or socket setup fails.
    func start() async -> Bool {
        guard !closing.get(), let target = await SendTarget.resolveAsync(host: address, udpPort: port), !closing.get() else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        var addr = target.sockaddr
        let connected: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(fd)
            return false
        }
        fdWord.store(Int64(fd))
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.drainIncoming(fd: fd)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        readSource.withLock { slot in
            slot = source
        }
        source.resume()
        return true
    }

    /// Zero-lock, zero-closure non-blocking send directly to the connected UDP socket.
    func send(_ datagram: Data) {
        let fd = Int32(truncatingIfNeeded: fdWord.load())
        guard fd >= 0, !closing.get() else { return }
        datagram.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = Darwin.send(fd, base, raw.count, MSG_DONTWAIT)
        }
    }

    /// Stops delivering incoming datagrams immediately and defers closing the
    /// UDP socket briefly so the host's ACK to our final `TERMINATION` datagram
    /// does not bounce with ICMP Port Unreachable before the host reads our
    /// trailing ENet `DISCONNECT` datagram.
    func close() {
        closing.set(true)
        fdWord.store(-1)
        let source = readSource.withLock { slot -> (any DispatchSourceRead)? in
            let existing = slot
            slot = nil
            return existing
        }
        guard let source else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(25)) {
            source.cancel()
        }
    }

    private func drainIncoming(fd: Int32) {
        autoreleasepool {
            withUnsafeTemporaryAllocation(byteCount: Self.maxDatagramBytes, alignment: 16) { buffer in
                guard let base = buffer.baseAddress else { return }
                while true {
                    let count = Darwin.recv(fd, base, buffer.count, MSG_DONTWAIT)
                    if count <= 0 {
                        break
                    }
                    if !closing.get() {
                        deliver(Data(bytes: base, count: count))
                    }
                }
            }
        }
    }

    /// On the receive queue: the newest handler, then the datagram.
    private func deliver(_ data: Data) {
        if let fresh = handlerMail.take() {
            handler.replace(with: fresh)
        }
        handler.current?.handle(data)
    }
}

/// The host's media ports pinged every half second from one socket each.
final class MoonlightMediaPinger: Sendable {
    static let intervalMs = 500

    private final class Lane: Sendable {
        let connection: NWConnection

        init(address: String, port: UInt16) {
            connection = NWConnection(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: port) ?? .any, using: .udp)
        }
    }

    private let lanes: [Lane]
    private let payload: String
    private let queue = DispatchQueue(label: "dish.moonlight.media-ping", qos: .utility)
    private let timer = Mutex<(any DispatchSourceTimer)?>(nil)
    private let sequence = AtomicWord()
    private let sent = AtomicCounter()

    /// The lanes the SETUPs named; a port the host did not name gets none.
    init(address: String, videoPort: UInt16?, audioPort: UInt16?, payload: String) {
        lanes = [videoPort, audioPort].compactMap(\.self).map { Lane(address: address, port: $0) }
        self.payload = payload
    }

    /// Which form the pings take, for the session log.
    var mode: String {
        MoonlightMediaPing.usable(payload) ? "SS_PING" : "legacy PING"
    }

    var pingsSent: Int {
        Int(sent.current())
    }

    /// The first ping goes out at once: the host counts its initial-ping
    /// deadline from its own session start, not from when the control link comes up.
    func start() {
        for lane in lanes {
            lane.connection.start(queue: queue)
            drain(lane)
        }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .milliseconds(Self.intervalMs), leeway: .milliseconds(50))
        source.setEventHandler { [weak self] in self?.ping() }
        timer.withLock { $0 = source }
        source.resume()
    }

    func stop() {
        timer.withLock { source in
            source?.cancel()
            source = nil
        }
        lanes.forEach { $0.connection.cancel() }
    }

    private func ping() {
        let number = UInt32(truncatingIfNeeded: sequence.fetchAdd(1))
        let datagram = MoonlightMediaPing.usable(payload) ? MoonlightMediaPing
            .ssPing(payload: payload, sequence: number) : MoonlightMediaPing.legacy
        for lane in lanes {
            lane.connection.send(content: datagram, completion: .contentProcessed { _ in })
        }
        sent.increment()
    }

    private func drain(_ lane: Lane) {
        lane.connection.receiveMessage { [weak self] _, _, _, error in
            guard let self, error == nil else { return }
            drain(lane)
        }
    }
}
