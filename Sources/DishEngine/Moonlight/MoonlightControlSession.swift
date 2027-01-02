// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The Moonlight control stream: the ENet handshake, the sealed reliable
// sends (pads, touch, motion, battery, the mouse, the keepalive, the
// termination) and the host's events back.
//
// LOCK-FREE HOT PATHS:
// `EnetClient` lives strictly on one dedicated ENet thread (`ThreadRole.send`)
// fed by a bounded lock-free MPSC `LockFreeObjectRing` and woken via a
// lifetime-owned wake pipe with `.sequentiallyConsistent` Dekker ordering.
// Outbound packets claim their AES-GCM control sequence atomically and seal
// on the caller thread before enqueuing (so a slow seal never blocks ENet or
// ACKs), and inbound payloads decrypt & dispatch on a dedicated serial
// `eventQueue` (so slow decrypts never block ENet or outbound reports).
// ZERO locks are acquired on `.input`, `.send`, `.moonlightUdp`, `.heartbeat`,
// or `.feedback`.

import CryptoKit
import Darwin
import DishCore
import Foundation
import Synchronization

/// Serial off-main queue draining Moonlight ENet threads and closing sockets so
/// `@MainActor` never blocks on `loopDrained.wait` during teardown.
private let moonlightControlTeardownQueue = DispatchQueue(
    label: "com.tinkernorth.dish.moonlight.controlTeardown",
    qos: .userInitiated
)

/// The datagram plumbing under the session: a UDP socket in production.
/// Datagrams from the host arrive on the handler, from one queue.
protocol MoonlightControlTransport: AnyObject, Sendable {
    func setOnDatagram(_ handle: @escaping @Sendable (Data) -> Void)
    func send(_ datagram: Data)
    func close()
}

/// The control stream's crypto under one session's key: the seal of an
/// outbound packet under the control sequence it claimed, and the open of a
/// host packet under the sequence it carries.
struct MoonlightControlCipher: Sendable {
    let seal: @Sendable (_ seq: UInt32, _ plaintext: Data) -> Data?
    let open: @Sendable (_ packet: Data) -> MoonlightControlPacket.Opened

    /// AES-GCM under the rikey, the key made once for the session.
    static func aesGcm(rikey: Data) -> MoonlightControlCipher {
        let key = SymmetricKey(data: rikey)
        return MoonlightControlCipher(
            seal: { seq, plaintext in MoonlightControlPacket.seal(key: key, seq: seq, plaintext: plaintext) },
            open: { packet in MoonlightControlPacket.open(key: key, packet: packet) }
        )
    }
}

/// Lock-free command item delivered through the MPSC ring to the single ENet thread.
final class EnetCommand: Sendable {
    enum Payload: Sendable {
        case connect(CheckedContinuation<Bool, Never>)
        case sendOne(Data)
        case sendPair(Data, Data)
        case datagram(Data)
        case tick
        case stop(termination: Data?)
        case flush(DispatchGroup)
    }

    let payload: Payload

    init(_ payload: Payload) {
        self.payload = payload
    }
}

final class DisconnectReasonBox: Sendable {
    let reason: String

    init(_ reason: String) {
        self.reason = reason
    }
}

final class MoonlightControlSession: Sendable {
    enum State: Int, Equatable {
        case idle = 0
        case connecting = 1
        case connected = 2
        case closed = 3
    }

    static let handshakeTimeoutMs: Int64 = 5000
    static let handshakePollMs: Int64 = 100
    static let pingIntervalMs: Int64 = 500
    private static let commandRingCapacity = 4096
    private static let enetJoinSeconds = 2.0

    let transport: any MoonlightControlTransport
    let connectData: UInt32
    let now: @Sendable () -> Int64
    let random: @Sendable () -> UInt32
    let onEvent: @Sendable (MoonlightEvent) -> Void
    let onClosed: @Sendable () -> Void
    let cipher: MoonlightControlCipher

    /// Serial queue executing inbound payload decryption (`cipher.open`) and
    /// `onEvent` delivery in arrival order without blocking the ENet thread.
    let eventQueue = ThreadRole.moonlightUdp.queue(label: "dish.moonlight.events", qos: .userInteractive)
    let commandRing = LockFreeObjectRing<EnetCommand>(capacity: commandRingCapacity)
    let sequencesClaimed = Atomic<UInt64>(0)
    let sending = Atomic<Bool>(false)
    let stateWord = Atomic<Int>(State.idle.rawValue)
    let cachedRoundTripMs = Atomic<Int>(-1)
    let acksSentWord = Atomic<Int>(0)
    let retransmitsWord = Atomic<Int>(0)
    let unknownCommandsWord = Atomic<Int>(0)
    let disconnectReasonBox = WaitFreeBox<DisconnectReasonBox>(nil, name: "moonlight.disconnectReason")

    let loopStarted = Atomic<Bool>(false)
    let loopStopped = Atomic<Bool>(false)
    let loopSleeping = Atomic<Bool>(false)
    let tickQueued = Atomic<Bool>(false)
    let loopThreadId = Atomic<Int64>(0)
    let loopDrained = DispatchGroup()
    /// Lifetime-owned wake pipe allocated in `init` and closed ONLY in `deinit`
    /// after the ENet thread exits (zero fd use-after-close).
    let wakeReadFd: Int32
    let wakeWriteFd: Int32

    convenience init(
        rikey: Data,
        connectData: UInt32,
        transport: any MoonlightControlTransport,
        now: @escaping @Sendable () -> Int64,
        random: @escaping @Sendable () -> UInt32 = { UInt32.random(in: 0 ... UInt32.max) },
        onEvent: @escaping @Sendable (MoonlightEvent) -> Void,
        onClosed: @escaping @Sendable () -> Void
    ) {
        self.init(
            cipher: .aesGcm(rikey: rikey),
            connectData: connectData,
            transport: transport,
            now: now,
            random: random,
            onEvent: onEvent,
            onClosed: onClosed
        )
    }

    init(
        cipher: MoonlightControlCipher,
        connectData: UInt32,
        transport: any MoonlightControlTransport,
        now: @escaping @Sendable () -> Int64,
        random: @escaping @Sendable () -> UInt32,
        onEvent: @escaping @Sendable (MoonlightEvent) -> Void,
        onClosed: @escaping @Sendable () -> Void
    ) {
        self.cipher = cipher
        self.connectData = connectData
        self.transport = transport
        self.now = now
        self.random = random
        self.onEvent = onEvent
        self.onClosed = onClosed
        let (readFd, writeFd) = openNonBlockingWakePipe()
        wakeReadFd = readFd
        wakeWriteFd = writeFd
        transport.setOnDatagram { [weak self] datagram in self?.received(datagram) }
    }

    deinit {
        stop()
        if wakeWriteFd >= 0 {
            Darwin.close(wakeWriteFd)
        }
        if wakeReadFd >= 0 {
            Darwin.close(wakeReadFd)
        }
    }

    var state: State {
        State(rawValue: stateWord.load(ordering: .acquiring)) ?? .closed
    }

    var roundTripMs: Int64? {
        let ms = cachedRoundTripMs.load(ordering: .acquiring)
        return ms >= 0 ? Int64(ms) : nil
    }

    /// Why the link ended, and what it did, for the session log.
    var linkReport: String {
        let reason = disconnectReasonBox.withValue { $0?.reason } ?? "closed"
        let acks = acksSentWord.load(ordering: .relaxed)
        let retransmits = retransmitsWord.load(ordering: .relaxed)
        let unknown = unknownCommandsWord.load(ordering: .relaxed)
        return "\(reason); acks \(acks), retransmits \(retransmits), unknown \(unknown)"
    }

    /// Sends CONNECT and waits for VERIFY_CONNECT, retransmitting until the deadline.
    func connect() async -> Bool {
        guard !loopStopped.load(ordering: .acquiring) else { return false }
        ensureLoopStarted()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            if !enqueueCommand(EnetCommand(.connect(continuation))) {
                continuation.resume(returning: false)
            }
        }
    }

    func sendControllerState(_ frame: MoonlightInput.PadFrame) {
        sendPlaintext(MoonlightInput.controllerMulti(frame))
    }

    func sendControllerArrival(_ arrival: MoonlightInput.PadArrival) {
        sendPlaintext(MoonlightInput.controllerArrival(arrival))
    }

    func sendControllerReplug(number: UInt8, otherPadsMask: UInt16, arrival: MoonlightInput.PadArrival) {
        let unplug = MoonlightInput.controllerMulti(MoonlightInput.PadFrame(controller: number, activeMask: otherPadsMask))
        sendPlaintextPair(unplug, MoonlightInput.controllerArrival(arrival))
    }

    func sendControllerTouch(controller: UInt8, emission: MoonlightTouchEmission) {
        let packet = MoonlightInput.controllerTouch(
            controller: controller,
            event: emission.event,
            pointerId: emission.pointerId,
            x: emission.x,
            y: emission.y,
            pressure: emission.pressure
        )
        sendPlaintext(packet)
    }

    func sendControllerMotion(controller: UInt8, type: UInt8, x: Float, y: Float, z: Float) {
        sendPlaintext(MoonlightInput.controllerMotion(controller: controller, type: type, x: x, y: y, z: z))
    }

    func sendControllerBattery(controller: UInt8, state: UInt8, percentage: UInt8) {
        sendPlaintext(MoonlightInput.controllerBattery(controller: controller, state: state, percentage: percentage))
    }

    func sendMouseMoveRel(deltaX: Int16, deltaY: Int16) {
        sendPlaintext(MoonlightInput.mouseMoveRel(deltaX: deltaX, deltaY: deltaY))
    }

    func sendMouseButton(down: Bool, button: UInt8) {
        sendPlaintext(MoonlightInput.mouseButton(down: down, button: button))
    }

    func sendMouseScroll(amount: Int16) {
        sendPlaintext(MoonlightInput.mouseScroll(amount: amount))
    }

    func sendMouseHScroll(amount: Int16) {
        sendPlaintext(MoonlightInput.mouseHScroll(amount: amount))
    }

    func sendMouseMoveAbs(x: Int16, y: Int16, refWidth: Int16, refHeight: Int16) {
        sendPlaintext(MoonlightInput.mouseMoveAbs(x: x, y: y, refWidth: refWidth, refHeight: refHeight))
    }

    func sendKeyboard(down: Bool, keyCode: UInt16, modifiers: UInt8) {
        sendPlaintext(MoonlightInput.keyboard(down: down, keyCode: keyCode, modifiers: modifiers))
    }

    func sendUtf8Text(_ text: String) {
        sendPlaintext(MoonlightInput.utf8Text(text))
    }

    func sendTouchEvent(eventType: UInt8, pointerId: UInt32, x: Float, y: Float, pressure: Float = 1.0) {
        sendPlaintext(MoonlightInput.touchEvent(eventType: eventType, pointerId: pointerId, x: x, y: y, pressure: pressure))
    }

    func sendPenEvent(eventType: UInt8, toolType: UInt8, buttons: UInt8, x: Float, y: Float, pressure: Float, tilt: UInt8) {
        sendPlaintext(MoonlightInput.penEvent(
            eventType: eventType,
            toolType: toolType,
            penButtons: buttons,
            x: x,
            y: y,
            pressure: pressure,
            tilt: tilt
        ))
    }

    func sendIdrRequest() {
        sendPlaintext(MoonlightInput.idrFrame())
    }

    func sendRfi(startFrame: UInt32, endFrame: UInt32) {
        sendPlaintext(MoonlightInput.referenceFrameInvalidation(startFrame: startFrame, endFrame: endFrame))
    }

    func sendFrameFecStatus(
        frameIndex: UInt32,
        highestSeq: UInt16,
        nextContiguousSeq: UInt16,
        missingPackets: UInt16,
        fecRecovered: UInt16
    ) {
        sendPlaintext(MoonlightInput.frameFecStatus(
            frameIndex: frameIndex,
            highestSeq: highestSeq,
            nextContiguousSeq: nextContiguousSeq,
            missingPackets: missingPackets,
            fecRecovered: fecRecovered
        ))
    }

    func seal(_ plaintext: Data) -> Data? {
        let seq = UInt32(truncatingIfNeeded: sequencesClaimed.wrappingAdd(1, ordering: .acquiringAndReleasing).oldValue)
        return cipher.seal(seq, plaintext)
    }

    func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        withUnsafeTemporaryAllocation(byteCount: 64, alignment: 1) { scratch in
            guard let base = scratch.baseAddress else { return }
            while Darwin.read(wakeReadFd, base, 64) > 0 {}
        }
    }

    private func received(_ datagram: Data) {
        guard !loopStopped.load(ordering: .acquiring) else { return }
        _ = enqueueCommand(EnetCommand(.datagram(datagram)))
    }

    private func sendPlaintext(_ plaintext: Data) {
        guard sending.load(ordering: .acquiring), !loopStopped.load(ordering: .acquiring), let sealed = seal(plaintext) else { return }
        _ = enqueueCommand(EnetCommand(.sendOne(sealed)))
    }

    private func sendPlaintextPair(_ first: Data, _ second: Data) {
        guard sending.load(ordering: .acquiring),
              !loopStopped.load(ordering: .acquiring),
              let firstSealed = seal(first),
              let secondSealed = seal(second) else { return }
        _ = enqueueCommand(EnetCommand(.sendPair(firstSealed, secondSealed)))
    }

    var isOnLoopThread: Bool {
        let tid = loopThreadId.load(ordering: .acquiring)
        return tid != 0 && tid == Int64(pthread_mach_thread_np(pthread_self()))
    }

    private func ensureLoopStarted() {
        guard !loopStarted.exchange(true, ordering: .acquiringAndReleasing) else { return }
        loopDrained.enter()
        let drained = loopDrained
        let thread = Thread { [weak self] in
            ThreadRole.send.enterThread()
            self?.loopThreadId.store(Int64(pthread_mach_thread_np(pthread_self())), ordering: .releasing)
            defer {
                self?.loopThreadId.store(0, ordering: .releasing)
                drained.leave()
            }
            self?.runEnetLoop()
        }
        thread.name = "dish.moonlight.enet"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func waitForLoopDrain() {
        guard loopStarted.load(ordering: .acquiring), !isOnLoopThread else { return }
        if loopDrained.wait(timeout: .now()) == .success {
            return
        }
        blockingRegion("moonlight.enetJoin")
        _ = loopDrained.wait(timeout: .now() + Self.enetJoinSeconds)
    }

    @discardableResult
    func enqueueCommand(_ command: EnetCommand) -> Bool {
        guard commandRing.enqueue(command) else { return false }
        if loopSleeping.load(ordering: .sequentiallyConsistent) {
            wakeLoop()
        }
        return true
    }

    func wakeLoop() {
        guard wakeWriteFd >= 0 else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWriteFd, &byte, 1)
    }
}

extension MoonlightControlSession {
    /// Graceful teardown: TERMINATION, then the ENet disconnect, then the socket.
    func stop() {
        let firstStop = !loopStopped.exchange(true, ordering: .acquiringAndReleasing)
        guard firstStop else {
            waitForLoopDrain()
            return
        }
        let termination = sending.load(ordering: .acquiring) ? seal(MoonlightInput.termination()) : nil
        sending.store(false, ordering: .releasing)
        if loopStarted.load(ordering: .acquiring) {
            _ = enqueueCommand(EnetCommand(.stop(termination: termination)))
            wakeLoop()
            waitForLoopDrain()
        } else {
            stateWord.store(State.closed.rawValue, ordering: .releasing)
        }
        transport.close()
    }

    /// Non-blocking graceful teardown for `@MainActor`: enqueues TERMINATION and
    /// wakes ENet immediately, offloading loop drain and socket close to a serial
    /// background queue so `@MainActor` never stalls up to `enetJoinSeconds`.
    func stopAsync() {
        let firstStop = !loopStopped.exchange(true, ordering: .acquiringAndReleasing)
        guard firstStop else { return }
        let termination = sending.load(ordering: .acquiring) ? seal(MoonlightInput.termination()) : nil
        sending.store(false, ordering: .releasing)
        let hadLoop = loopStarted.load(ordering: .acquiring)
        if hadLoop {
            _ = enqueueCommand(EnetCommand(.stop(termination: termination)))
            wakeLoop()
        } else {
            stateWord.store(State.closed.rawValue, ordering: .releasing)
        }
        moonlightControlTeardownQueue.async {
            if hadLoop {
                self.waitForLoopDrain()
            }
            self.transport.close()
        }
    }

    /// Test helper draining all commands already enqueued on the ENet thread.
    func flushEnetForTesting(timeoutSeconds: Double = 5.0) {
        guard loopStarted.load(ordering: .acquiring), !loopStopped.load(ordering: .acquiring), !isOnLoopThread else { return }
        let group = DispatchGroup()
        group.enter()
        if enqueueCommand(EnetCommand(.flush(group))) {
            blockingRegion("moonlight.flushEnet")
            _ = group.wait(timeout: .now() + timeoutSeconds)
        } else {
            group.leave()
        }
    }

    /// Test helper draining queued host-event decryption/delivery on `eventQueue`.
    func flushEventsForTesting(timeoutSeconds: Double = 5.0) {
        let group = DispatchGroup()
        group.enter()
        eventQueue.async {
            group.leave()
        }
        blockingRegion("moonlight.flushEvents")
        _ = group.wait(timeout: .now() + timeoutSeconds)
    }

    /// Heartbeat tick (`ThreadRole.heartbeat`): ZERO locks, coalesced via `tickQueued`.
    func tick() {
        guard sending.load(ordering: .acquiring),
              !loopStopped.load(ordering: .acquiring),
              !tickQueued.exchange(true, ordering: .acquiringAndReleasing) else { return }
        if !enqueueCommand(EnetCommand(.tick)) {
            tickQueued.store(false, ordering: .releasing)
        }
    }
}
