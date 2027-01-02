// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import Foundation
import Synchronization
@testable import DishCore

/// A real loopback Moonlight ENet control peer on one socket and one thread:
/// answers CONNECT with VERIFY_CONNECT, acknowledges every reliable command,
/// decrypts sealed AES-GCM control packets with the session `rikey`, stamps
/// arrivals immediately after decrypt, and sends sealed rumble and RGB-LED
/// events back on channel 0. Uses untracked `Mutex` outside `LOCK_STATS`.
final class BenchLoopbackMoonlightHost: Sendable {
    struct Received: Equatable, Sendable {
        var command: UInt8
        var channel: UInt8
        var reliableSequence: UInt16
        var seq: UInt32?
        var type: UInt16?
        var inputType: UInt32?
        var controller: UInt16?
        var rightX: Int16 = 0
        var rightY: Int16 = 0
        var ns: UInt64 = 0

        var number: UInt8 {
            command & EnetProtocol.commandMask
        }
    }

    private struct PeerAddress: Sendable {
        let address: in_addr_t
        let port: in_port_t

        init(_ from: sockaddr_in) {
            address = from.sin_addr.s_addr
            port = from.sin_port
        }

        var socketAddress: sockaddr_in {
            var socketAddress = sockaddr_in()
            socketAddress.sin_family = sa_family_t(AF_INET)
            socketAddress.sin_addr.s_addr = address
            socketAddress.sin_port = port
            return socketAddress
        }
    }

    private struct HostState: Sendable {
        let capacity: Int
        var received: [Received] = []
        var peer: PeerAddress?
        var outgoingReliable: UInt16 = 0
        var outgoingControlSeq: UInt32 = 0

        init(capacity: Int) {
            self.capacity = capacity
            received.reserveCapacity(capacity)
        }

        mutating func keep(_ item: Received) {
            guard received.count < capacity else { return }
            received.append(item)
        }
    }

    static let peerId: UInt16 = 0x42
    static let sessionId: UInt8 = 2
    private static let rikeyBytes = 16
    private static let connectIdOffset = 36
    private static let controlSeqOffset = 4

    let port: UInt16
    let rikey: Data
    private let key: SymmetricKey
    private let fd: Int32
    private let running = Atomic<Bool>(false)
    private let finished = DispatchSemaphore(value: 0)
    private let delivered = Atomic<Int>(0)
    private let state: Mutex<HostState>

    init(capacity: Int) throws {
        let socket = try BenchLoopbackSocket()
        let rikey = Data((0 ..< Self.rikeyBytes).map { _ in UInt8.random(in: .min ... .max) })
        port = socket.port
        fd = socket.fd
        self.rikey = rikey
        key = SymmetricKey(data: rikey)
        state = Mutex(HostState(capacity: capacity))
    }

    deinit {
        stop()
        close(fd)
    }

    var datagramsSent: Int {
        delivered.load(ordering: .acquiring)
    }

    var receivedCount: Int {
        state.withLock { $0.received.count }
    }

    func start() {
        guard !running.exchange(true, ordering: .acquiringAndReleasing) else { return }
        let thread = Thread { [self] in
            receiveLoop()
            finished.signal()
        }
        thread.name = "BenchLoopbackMoonlightHost"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        guard running.exchange(false, ordering: .acquiringAndReleasing) else { return }
        finished.wait()
    }

    func take() -> [Received] {
        state.withLock { held in
            let taken = held.received
            held.received.removeAll(keepingCapacity: true)
            return taken
        }
    }

    func clear() {
        state.withLock { $0.received.removeAll(keepingCapacity: true) }
    }

    func sendRumble(controller: UInt16, low: UInt16, high: UInt16) {
        var plaintext = ByteWriter(capacity: 14)
        plaintext.u16LE(MoonlightProtocol.eventRumbleData)
        plaintext.u16LE(10)
        plaintext.u32LE(0)
        plaintext.u16LE(controller)
        plaintext.u16LE(low)
        plaintext.u16LE(high)
        sendEvent(plaintext.data)
    }

    func sendRgbLed(controller: UInt16, red: UInt8, green: UInt8, blue: UInt8) {
        var plaintext = ByteWriter(capacity: 9)
        plaintext.u16LE(MoonlightProtocol.eventRgbLed)
        plaintext.u16LE(5)
        plaintext.u16LE(controller)
        plaintext.u8(red)
        plaintext.u8(green)
        plaintext.u8(blue)
        sendEvent(plaintext.data)
    }

    private func sendEvent(_ plaintext: Data) {
        state.withLock { held in
            guard let peer = held.peer else { return }
            let seq = held.outgoingControlSeq
            held.outgoingControlSeq &+= 1
            guard let sealed = MoonlightControlPacket.seal(key: key, seq: seq, plaintext: plaintext) else { return }
            held.outgoingReliable &+= 1
            var writer = hostHeader()
            EnetWire.commandHeader(
                &writer,
                command: EnetProtocol.commandSendReliable | EnetProtocol.flagAcknowledge,
                channel: EnetProtocol.dataChannel,
                reliableSequence: held.outgoingReliable
            )
            writer.u16BE(UInt16(truncatingIfNeeded: sealed.count))
            writer.append(sealed)
            if sendDatagram(writer.data, to: peer) {
                delivered.wrappingAdd(1, ordering: .relaxed)
            }
        }
    }

    private func receiveLoop() {
        var buffer = [UInt8](repeating: 0, count: Int(EnetProtocol.maximumMtu))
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
            handle(Data(buffer[0 ..< count]), from: PeerAddress(from))
        }
    }

    private func handle(_ datagram: Data, from peer: PeerAddress) {
        var reader = ByteReader(datagram)
        guard let header = EnetWire.readDatagramHeader(&reader), !header.compressed else { return }
        while reader.remaining >= EnetProtocol.commandHeaderLength, let command = EnetWire.readCommandHeader(&reader) {
            guard let size = EnetProtocol.size(ofCommand: command.number),
                  let body = reader.take(size - EnetProtocol.commandHeaderLength),
                  let payload = countedPayload(command.number, body: body, &reader) else { return }
            act(on: command, body: body, payload: payload, from: peer)
            if command.wantsAcknowledge, let sentTime = header.sentTime {
                reply(acknowledgement(of: command, sentTime: sentTime), to: peer)
            }
        }
    }

    private func countedPayload(_ number: UInt8, body: Data, _ reader: inout ByteReader) -> Data? {
        guard let offset = EnetProtocol.dataLengthOffset(ofCommand: number) else { return Data() }
        var bodyReader = ByteReader(body)
        guard bodyReader.skip(offset - EnetProtocol.commandHeaderLength), let length = bodyReader.u16BE() else { return nil }
        return reader.take(Int(length))
    }

    private func act(on command: EnetCommandHeader, body: Data, payload: Data, from peer: PeerAddress) {
        var received = Received(command: command.command, channel: command.channel, reliableSequence: command.reliableSequence)
        switch command.number {
        case EnetProtocol.commandConnect:
            answerConnect(body, from: peer)
        case EnetProtocol.commandSendReliable:
            read(sealed: payload, into: &received)
        default:
            break
        }
        received.ns = benchNow()
        let kept = received
        state.withLock { $0.keep(kept) }
    }

    private func answerConnect(_ connect: Data, from peer: PeerAddress) {
        var reader = ByteReader(connect)
        guard reader.skip(Self.connectIdOffset), let connectId = reader.u32BE() else { return }
        state.withLock { $0.peer = peer }
        var writer = hostHeader()
        EnetWire.commandHeader(
            &writer,
            command: EnetProtocol.commandVerifyConnect | EnetProtocol.flagAcknowledge,
            channel: EnetProtocol.systemChannel,
            reliableSequence: 1
        )
        writer.u16BE(Self.peerId)
        writer.u8(Self.sessionId)
        writer.u8(Self.sessionId)
        for limit in [EnetProtocol.defaultMtu, EnetProtocol.maximumWindowSize, EnetProtocol.channelCount, 0, 0] {
            writer.u32BE(limit)
        }
        for throttle in [EnetProtocol.throttleInterval, EnetProtocol.throttleAcceleration, EnetProtocol.throttleDeceleration] {
            writer.u32BE(throttle)
        }
        writer.u32BE(connectId)
        reply(writer.data, to: peer)
    }

    private func read(sealed packet: Data, into received: inout Received) {
        guard case let .plaintext(plaintext) = MoonlightControlPacket.open(key: key, packet: packet) else { return }
        var header = ByteReader(packet)
        var reader = ByteReader(plaintext)
        guard header.skip(Self.controlSeqOffset), let seq = header.u32LE(), let type = reader.u16LE() else { return }
        received.seq = seq
        received.type = type
        guard type == MoonlightProtocol.packetInputData, reader.skip(6), let inputType = reader.u32LE() else { return }
        received.inputType = inputType
        switch inputType {
        case MoonlightInputType.controllerMulti:
            guard reader.skip(2),
                  let controller = reader.u16LE(),
                  reader.skip(12),
                  let rightX = reader.u16LE(),
                  let rightY = reader.u16LE() else { return }
            received.controller = controller
            received.rightX = Int16(bitPattern: rightX)
            received.rightY = Int16(bitPattern: rightY)
        case MoonlightInputType.controllerArrival, MoonlightInputType.controllerTouch,
             MoonlightInputType.controllerMotion, MoonlightInputType.controllerBattery:
            received.controller = reader.u8().map(UInt16.init)
        default:
            break
        }
    }

    private func reply(_ datagram: Data, to peer: PeerAddress) {
        if sendDatagram(datagram, to: peer) {
            delivered.wrappingAdd(1, ordering: .relaxed)
        }
    }

    private func acknowledgement(of command: EnetCommandHeader, sentTime: UInt16) -> Data {
        var writer = hostHeader()
        EnetWire.commandHeader(
            &writer,
            command: EnetProtocol.commandAcknowledge,
            channel: command.channel,
            reliableSequence: command.reliableSequence
        )
        writer.u16BE(command.reliableSequence)
        writer.u16BE(sentTime)
        return writer.data
    }

    private func hostHeader() -> ByteWriter {
        let nowMs = benchNow() / 1_000_000
        return EnetWire.header(
            outgoingPeerId: 0,
            outgoingSessionId: Self.sessionId,
            sentTime: UInt16(truncatingIfNeeded: nowMs)
        )
    }

    private func sendDatagram(_ datagram: Data, to peer: PeerAddress) -> Bool {
        var destination = peer.socketAddress
        let written = datagram.withUnsafeBytes { raw in
            withUnsafePointer(to: &destination) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { target in
                    sendto(fd, raw.baseAddress, raw.count, 0, target, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return written == datagram.count
    }
}
