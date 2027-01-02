// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The UDP under a Moonlight session: the control stream's socket, and the
// pings that keep the host's video and audio ports open. One long-lived
// socket per media stream, and it has to be: the host learns where to send
// from the source address of the ping and streams back to that socket, so a
// throwaway socket per ping tells it a new port every time. Whatever arrives
// on them is read into a stack discard buffer with zero heap allocations.

import Darwin
import DishCore
import Foundation
import Synchronization

/// The session's handler for the host's datagrams, as the mailbox carries it
/// to the receive queue.
final class DatagramHandlerBox: Sendable {
    let handle: @Sendable (Data) -> Void

    init(_ handle: @escaping @Sendable (Data) -> Void) {
        self.handle = handle
    }
}

/// Atomic fd + active-sender refcount holder shared between `UdpControlTransport`
/// and its `DispatchSourceRead` cancel handler so `Darwin.close(fd)` runs once
/// strictly after every in-flight `Darwin.send` AND the read source complete.
private final class AtomicUdpFdState: Sendable {
    private static let fdMask: Int64 = 0xFFFF_FFFF
    private static let noFdBits = Int64(UInt32(bitPattern: -1))
    private static let closingBit: Int64 = 1 << 32
    private static let sourceCancelledBit: Int64 = 1 << 33
    private static let senderShift: Int64 = 34
    private static let senderStep: Int64 = 1 << senderShift
    private static let senderCountMask: Int64 = ~((1 << senderShift) - 1)

    private let raw = Atomic<Int64>(noFdBits)

    func install(fd: Int32) {
        raw.store(Int64(UInt32(bitPattern: fd)), ordering: .releasing)
    }

    func markClosing() {
        _ = raw.bitwiseOr(Self.closingBit, ordering: .acquiringAndReleasing)
    }

    func withActiveFd(_ body: (Int32) -> Void) {
        var state = raw.load(ordering: .acquiring)
        while true {
            let fd = Self.extractFd(state)
            guard fd >= 0, (state & Self.closingBit) == 0 else { return }
            let (exchanged, observed) = raw.compareExchange(
                expected: state,
                desired: state &+ Self.senderStep,
                ordering: .acquiringAndReleasing
            )
            if exchanged {
                defer { releaseSenderRef() }
                body(fd)
                return
            }
            state = observed
        }
    }

    func markSourceCancelledAndCloseIfDrained() {
        var state = raw.load(ordering: .acquiring)
        while true {
            let marked = state | Self.closingBit | Self.sourceCancelledBit
            let remainingSenders = marked & Self.senderCountMask
            let canClose = remainingSenders == 0 && Self.extractFd(marked) >= 0
            let desired = canClose ? ((marked & ~Self.fdMask) | Self.noFdBits) : marked
            let (exchanged, observed) = raw.compareExchange(
                expected: state,
                desired: desired,
                ordering: .acquiringAndReleasing
            )
            if exchanged {
                if canClose {
                    Darwin.close(Self.extractFd(state))
                }
                return
            }
            state = observed
        }
    }

    private func releaseSenderRef() {
        var state = raw.load(ordering: .acquiring)
        while true {
            let decremented = state &- Self.senderStep
            let remainingSenders = decremented & Self.senderCountMask
            let canClose = remainingSenders == 0 && (decremented & Self.sourceCancelledBit) != 0 && Self.extractFd(decremented) >= 0
            let desired = canClose ? ((decremented & ~Self.fdMask) | Self.noFdBits) : decremented
            let (exchanged, observed) = raw.compareExchange(
                expected: state,
                desired: desired,
                ordering: .acquiringAndReleasing
            )
            if exchanged {
                if canClose {
                    Darwin.close(Self.extractFd(state))
                }
                return
            }
            state = observed
        }
    }

    private static func extractFd(_ state: Int64) -> Int32 {
        Int32(bitPattern: UInt32(truncatingIfNeeded: state & fdMask))
    }
}

/// Non-blocking connected BSD UDP socket to the host's control port,
/// delivering incoming datagrams on `ThreadRole.moonlightUdp` via a dispatch
/// read source and transmitting outbound datagrams directly via `MSG_DONTWAIT`
/// with ZERO locks, ZERO closure allocations, and atomic active-sender
/// refcounting so `Darwin.close(fd)` NEVER races an in-flight `Darwin.send`.
final class UdpControlTransport: MoonlightControlTransport, Sendable {
    private static let maxDatagramBytes = 2048

    private struct LifecycleState: Sendable {
        var readSource: (any DispatchSourceRead)?
        var closed = false
    }

    private let address: String
    private let port: UInt16
    private let queue: DispatchQueue
    private let handlerMail = Mailbox<DatagramHandlerBox>()
    /// The receive queue's own: the handler it took from the mail.
    private let handler = ReaderHeld<DatagramHandlerBox>()
    private let fdState = AtomicUdpFdState()
    private let closing = Atomic<Bool>(false)
    private let lifecycle = TrackedLock(LifecycleState(), "moonlight.udpLifecycle")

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
    /// UDP socket; returns `false` if resolution, socket setup, or concurrent
    /// `close()` prevents installation.
    func start() async -> Bool {
        guard !closing.load(ordering: .acquiring),
              let target = await SendTarget.resolveAsync(host: address, udpPort: port),
              !closing.load(ordering: .acquiring),
              let fd = Self.openConnectedUdpSocket(target: target) else { return false }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.drainIncoming(fd: fd)
        }
        let stateBox = fdState
        source.setCancelHandler {
            stateBox.markSourceCancelledAndCloseIfDrained()
        }
        let installed = lifecycle.withLock { state -> Bool in
            guard !state.closed, !closing.load(ordering: .acquiring) else { return false }
            fdState.install(fd: fd)
            state.readSource = source
            return true
        }
        guard installed else {
            source.setCancelHandler {}
            source.cancel()
            source.resume()
            Darwin.close(fd)
            return false
        }
        source.resume()
        return true
    }

    /// Zero-lock, zero-closure, fd-UAC-free non-blocking send directly to the
    /// connected UDP socket guarded by an atomic active-sender reference count.
    func send(_ datagram: Data) {
        fdState.withActiveFd { fd in
            datagram.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = Darwin.send(fd, base, raw.count, MSG_DONTWAIT)
            }
        }
    }

    /// Stops delivering incoming datagrams immediately, rejects new senders
    /// atomically, and defers cancelling the read source briefly so the host's
    /// ACK to our final `TERMINATION` does not bounce with ICMP Port Unreachable.
    func close() {
        closing.store(true, ordering: .releasing)
        fdState.markClosing()
        let source = lifecycle.withLock { state -> (any DispatchSourceRead)? in
            state.closed = true
            let existing = state.readSource
            state.readSource = nil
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
                    if !closing.load(ordering: .acquiring) {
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

    static func openConnectedUdpSocket(
        target: SendTarget,
        tos: Int32 = dscpExpeditedForwarding,
        serviceType: Int32 = Int32(NET_SERVICE_TYPE_VO)
    ) -> Int32? {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        let intSize = socklen_t(MemoryLayout<Int32>.size)
        var one: Int32 = 1
        var tosValue = tos
        var serviceValue = serviceType
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, intSize)
        _ = setsockopt(fd, IPPROTO_IP, IP_TOS, &tosValue, intSize)
        _ = setsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &serviceValue, intSize)
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var addr = target.sockaddr
        let connected: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }
}

/// The host's media ports pinged every half second from one non-blocking BSD
/// UDP socket each, draining returned media packets into a stack discard buffer
/// with ZERO per-packet `NWConnection` closure allocations.
final class MoonlightMediaPinger: Sendable {
    static let intervalMs = 500
    private static let discardBufferBytes = 2048

    private struct Lane: Sendable {
        let fd: Int32
        let readSource: any DispatchSourceRead
    }

    private struct State: Sendable {
        var started = false
        var stopped = false
        var timer: (any DispatchSourceTimer)?
        var lanes: [Lane] = []
    }

    private let address: String
    private let ports: [UInt16]
    private let payload: String
    private let queue = DispatchQueue(label: "dish.moonlight.media-ping", qos: .utility)
    private let state = TrackedLock(State(), "moonlight.mediaPinger")
    private let sequence = Atomic<Int64>(0)
    private let sent = Atomic<UInt64>(0)

    /// The lanes the SETUPs named; a port the host did not name gets none.
    init(address: String, videoPort: UInt16?, audioPort: UInt16?, payload: String) {
        self.address = address
        ports = [videoPort, audioPort].compactMap(\.self)
        self.payload = payload
    }

    deinit {
        stop()
    }

    /// Which form the pings take, for the session log.
    var mode: String {
        MoonlightMediaPing.usable(payload) ? "SS_PING" : "legacy PING"
    }

    var pingsSent: Int {
        Int(sent.load(ordering: .acquiring))
    }

    /// Opens non-blocking BSD UDP sockets on the pinger's serial queue and sends
    /// the first ping immediately.
    func start() {
        let shouldStart = state.withLock { current -> Bool in
            guard !current.started, !current.stopped else { return false }
            current.started = true
            return true
        }
        guard shouldStart else { return }
        queue.async { [weak self] in
            self?.openAndStartOnQueue()
        }
    }

    func stop() {
        let (timer, lanes) = state.withLock { current -> ((any DispatchSourceTimer)?, [Lane]) in
            current.stopped = true
            let existingTimer = current.timer
            let existingLanes = current.lanes
            current.timer = nil
            current.lanes = []
            return (existingTimer, existingLanes)
        }
        timer?.cancel()
        for lane in lanes {
            lane.readSource.cancel()
        }
    }

    private func openAndStartOnQueue() {
        guard !state.withLock({ $0.stopped }) else { return }
        var createdLanes: [Lane] = []
        createdLanes.reserveCapacity(ports.count)
        for port in ports {
            guard let target = SendTarget.resolve(host: address, udpPort: port),
                  let fd = UdpControlTransport.openConnectedUdpSocket(target: target) else { continue }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler {
                Self.discardIncoming(fd: fd)
            }
            source.setCancelHandler {
                Darwin.close(fd)
            }
            createdLanes.append(Lane(fd: fd, readSource: source))
        }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .milliseconds(Self.intervalMs), leeway: .milliseconds(50))
        source.setEventHandler { [weak self] in self?.pingOnQueue() }
        let installed = state.withLock { current -> Bool in
            guard !current.stopped else { return false }
            current.lanes = createdLanes
            current.timer = source
            return true
        }
        guard installed else {
            source.cancel()
            source.resume()
            for lane in createdLanes {
                lane.readSource.cancel()
                lane.readSource.resume()
            }
            return
        }
        for lane in createdLanes {
            lane.readSource.resume()
        }
        source.resume()
    }

    private func pingOnQueue() {
        let fds = state.withLock { current -> [Int32]? in
            guard !current.stopped else { return nil }
            return current.lanes.map(\.fd)
        }
        guard let fds else { return }
        let number = UInt32(truncatingIfNeeded: sequence.wrappingAdd(1, ordering: .acquiringAndReleasing).oldValue)
        let datagram = MoonlightMediaPing.usable(payload)
            ? MoonlightMediaPing.ssPing(payload: payload, sequence: number)
            : MoonlightMediaPing.legacy
        datagram.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for fd in fds {
                _ = Darwin.send(fd, base, raw.count, MSG_DONTWAIT)
            }
        }
        sent.wrappingAdd(1, ordering: .relaxed)
    }

    private static func discardIncoming(fd: Int32) {
        autoreleasepool {
            withUnsafeTemporaryAllocation(byteCount: discardBufferBytes, alignment: 16) { buffer in
                guard let base = buffer.baseAddress else { return }
                while Darwin.recv(fd, base, buffer.count, MSG_DONTWAIT) > 0 {}
            }
        }
    }
}
