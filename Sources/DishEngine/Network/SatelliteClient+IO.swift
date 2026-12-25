// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

/// The socket shell: seal and `sendto`, the heartbeat timer and the receive
/// loop. Framing and the AEAD are `PacketCodec` and `SessionCrypto`.
extension SatelliteClient {

    // MARK: - Seal and send

    /// Seal one inner frame and send it, on the caller's thread:
    /// `token(4 BE) | counter(4 BE) | ChaCha20-Poly1305(msgType | msgLen | payload)`.
    /// `encode` writes every one of the `payloadCount` bytes into a stack
    /// buffer that already holds the inner header, so CryptoKit's sealed box
    /// is the send's only allocation. Non-blocking: a full socket buffer
    /// drops the datagram rather than stalling the pad's queue, and every
    /// stream is loss-safe.
    func sendEncrypted(msgType: UInt16, payloadCount: Int, encode: (UnsafeMutableRawBufferPointer) -> Void) {
        let innerCount = ProtocolConstants.innerHeaderSize + payloadCount
        let datagramCount = ProtocolConstants.headerSize + innerCount + ProtocolConstants.authTagSize
        guard isOpen, datagramCount <= ProtocolConstants.udpDatagramMaxBytes else { return }
        withUnsafeTemporaryAllocation(byteCount: datagramCount, alignment: 16) { datagram in
            let inner = UnsafeMutableRawBufferPointer(
                rebasing: datagram[ProtocolConstants.headerSize ..< ProtocolConstants.headerSize + innerCount]
            )
            PacketCodec.writeInnerHeader(msgType: msgType, payloadCount: payloadCount, into: inner)
            encode(UnsafeMutableRawBufferPointer(rebasing: inner[ProtocolConstants.innerHeaderSize...]))
            let handedOver = gate.hold { sealAndSend(datagram, innerCount: innerCount) }
            if handedOver {
                tally.countSent(msgType)
            }
        }
    }

    /// The caller holds the gate, from the counter's claim to the `sendto`.
    /// A counter never wraps: past 2^32 − 1 the session goes silent, and the
    /// proactive re-key fires 268M packets before that.
    /// True once the datagram is sealed and handed to the socket.
    private func sealAndSend(_ datagram: UnsafeMutableRawBufferPointer, innerCount: Int) -> Bool {
        let (fd, target) = sendTarget()
        guard fd >= 0, let target, let claim = claimSend(), claim.sequence <= UInt64(UInt32.max) else { return false }
        let counter = UInt32(claim.sequence)
        let generation = claim.generation
        let box = UnsafeMutableRawBufferPointer(rebasing: datagram[ProtocolConstants.headerSize...])
        guard let sealed = try? SessionCrypto.seal(
            UnsafeRawBufferPointer(rebasing: box[..<innerCount]),
            into: box,
            key: generation.key,
            direction: .up,
            counter: counter,
            token: generation.token
        ) else { return false }
        PacketCodec.writeHeader(token: generation.token, counter: counter, into: datagram)
        var address = target.sockaddr
        blockingRegion("satellite.sendto")
        // A refused send is a dropped datagram: every stream is loss-safe.
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { destination in
                sendDatagram(
                    fd,
                    UnsafeRawPointer(datagram.baseAddress),
                    ProtocolConstants.headerSize + sealed,
                    MSG_DONTWAIT,
                    destination,
                    socklen_t(MemoryLayout<sockaddr_in>.size)
                )
            }
        }
        return true
    }

    // MARK: - Heartbeat

    /// The 2 s heartbeat (contract §Liveness); the first beat fires at once,
    /// so a fresh session proves the data path without waiting an interval.
    func startHeartbeat() {
        guard !heartbeatRunning.getAndSet(true) else { return }
        missedAcks.set(0)
        connectionAlive.set(true)
        let queue = heartbeatQueue
        let interval = Self.heartbeatIntervalMs
        heartbeatTimer.withLock { slot in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(interval), leeway: .milliseconds(heartbeatLeewayMs))
            timer.setEventHandler { [weak self] in self?.heartbeatTick() }
            timer.resume()
            slot = timer
        }
    }

    func stopHeartbeat() {
        heartbeatRunning.set(false)
        heartbeatTimer.withLock { slot in
            slot?.cancel()
            slot = nil
        }
    }

    /// The ping clock starts on this beat's own stamp; an in-flight ping
    /// keeps its clock, as `LatencyWindow` decides. Protocol 6 sessions holding
    /// the `screen` grant send `screenEpoch(u32 BE)` in the heartbeat payload.
    private func heartbeatTick() {
        guard heartbeatRunning.get() else { return }
        if ProtocolConstants.settledSpeaksV6(settledProtocolVersion), screenGranted.get() {
            let epoch = UInt32(truncatingIfNeeded: lastReadScreenEpoch.loadRelaxed())
            sendEncrypted(
                msgType: ProtocolConstants.msgHeartbeat,
                payloadCount: ProtocolConstants.heartbeatScreenEpochPayloadBytes
            ) { out in
                Encoders.writeHeartbeatScreenPayload(screenEpoch: epoch, into: out)
            }
        } else {
            sendEncrypted(msgType: ProtocolConstants.msgHeartbeat, payloadCount: 0) { _ in }
        }
        armLatencyPing(nowMs: Self.monotonicNowMs())
        if missedAcks.incrementAndGet() >= Self.heartbeatMissMax {
            connectionAlive.set(false)
        }
    }

    // MARK: - Receive loop

    /// The loop runs on a thread of its own at the pad's quality of service,
    /// with one datagram buffer on that thread's stack for its whole life and
    /// a wake pipe so teardown interrupts `poll` immediately.
    func startReceiveLoop() {
        let wakeReadFd = receiveWakeWrite.withLock { slot -> Int32? in
            guard !receiveRunning.getAndSet(true) else { return nil }
            receiveDrained.enter()
            let (readFd, writeFd) = openWakePipe()
            slot = writeFd
            return readFd
        }
        guard let wakeReadFd else { return }
        let drained = receiveDrained
        let threadIdWord = receiveThreadId
        let thread = Thread { [weak self] in
            ThreadRole.receive.enterThread()
            threadIdWord.store(Int64(pthread_mach_thread_np(pthread_self())))
            defer {
                threadIdWord.store(0)
                if wakeReadFd >= 0 {
                    Darwin.close(wakeReadFd)
                }
                drained.leave()
            }
            withUnsafeTemporaryAllocation(byteCount: ProtocolConstants.udpDatagramMaxBytes, alignment: 16) { buffer in
                while let client = self, client.receiveRunning.get() {
                    if !client.receiveOne(into: buffer, wakeReadFd: wakeReadFd) {
                        break
                    }
                }
            }
        }
        thread.name = "dish.satellite.receive"
        thread.qualityOfService = Self.receiveQualityOfService
        thread.start()
    }

    /// Signal the receive loop to stop and wake its blocked `poll` immediately
    /// without waiting for the thread to exit.
    func signalReceiveLoopStop() {
        let writeFd = receiveWakeWrite.withLock { slot -> Int32 in
            receiveRunning.set(false)
            let existing = slot
            slot = -1
            return existing
        }
        if writeFd >= 0 {
            var wakeByte: UInt8 = 1
            // Best-effort wake byte before closing the write end (which also triggers POLLHUP).
            _ = Darwin.write(writeFd, &wakeByte, 1)
            Darwin.close(writeFd)
        }
    }

    /// Wait for a stopping receive loop to exit so the fd can close safely.
    func waitForReceiveDrain() {
        if isOnReceiveThread || receiveDrained.wait(timeout: .now()) == .success {
            return
        }
        blockingRegion("satellite.receiveJoin")
        // The wake pipe interrupts `poll` in microseconds; the timeout bounds any scheduler stall.
        _ = receiveDrained.wait(timeout: .now() + receiveJoinSeconds)
    }

    /// Stop the loop and join it immediately via the wake pipe so the fd can
    /// close without racing a blocked `recv` onto a reused fd.
    func stopReceiveLoop() {
        signalReceiveLoopStop()
        waitForReceiveDrain()
    }

    /// Wait for one datagram via `poll` (or receive timeout fallback) and read
    /// it into the loop's stack buffer. Returns `false` if the socket is invalid
    /// or the wake pipe closed.
    private func receiveOne(into buffer: UnsafeMutableRawBufferPointer, wakeReadFd: Int32) -> Bool {
        let fd = receiveFd
        guard fd >= 0 else { return false }
        blockingRegion("satellite.recvfrom")
        var pollError = false
        if wakeReadFd >= 0 {
            var fds = (
                pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                pollfd(fd: wakeReadFd, events: Int16(POLLIN), revents: 0)
            )
            let ready = withUnsafeMutablePointer(to: &fds) { pair in
                pair.withMemoryRebound(to: pollfd.self, capacity: 2) { pointer in
                    Darwin.poll(pointer, 2, receiveTimeoutMs)
                }
            }
            guard ready > 0, receiveRunning.get() else { return receiveRunning.get() }
            if (fds.1.revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL)) != 0 {
                return false
            }
            if (fds.0.revents & Int16(POLLNVAL)) != 0 {
                return false
            }
            pollError = (fds.0.revents & Int16(POLLERR)) != 0
            guard (fds.0.revents & Int16(POLLIN | POLLERR | POLLHUP)) != 0 else { return true }
        }
        let flags: Int32 = wakeReadFd >= 0 ? MSG_DONTWAIT : 0
        let bytesRead = recv(fd, buffer.baseAddress, buffer.count, flags)
        // Drain any lingering socket error after POLLERR so poll() cannot busy-spin.
        if pollError, bytesRead <= 0 {
            var sockErr: Int32 = 0
            var errLen = socklen_t(MemoryLayout<Int32>.size)
            _ = getsockopt(fd, SOL_SOCKET, SO_ERROR, &sockErr, &errLen)
        }
        // Zero or less is the receive timeout's tick or a transient error:
        // the loop goes round and checks whether it still runs.
        guard bytesRead > 0 else { return true }
        processIncoming(UnsafeRawBufferPointer(rebasing: buffer[..<bytesRead]))
        return true
    }

    /// One whole datagram handed in as `Data`, as the tests hand them.
    func processIncoming(_ datagram: Data) {
        datagram.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in processIncoming(raw) }
    }

    /// One datagram where it lies, opened and dispatched on a slice of the
    /// plaintext, or refused: every failure is a silent drop, as on the
    /// sibling clients, and only a tally the Diagnostics page reads.
    func processIncoming(_ datagram: UnsafeRawBufferPointer) {
        guard let inner = openIncoming(datagram) else { return dropped.increment() }
        received.increment()
        dispatch(inner)
    }

    /// The header read in place, the token filter, the replay guard, the
    /// AEAD opened in place and bound to the direction, counter and token;
    /// nil for a datagram refused at any step.
    private func openIncoming(_ datagram: UnsafeRawBufferPointer) -> PacketCodec.InnerMessage? {
        guard let header = PacketCodec.parseHeader(datagram) else { return nil }
        if let fresh = generationMail.take() {
            receiveGeneration.replace(with: fresh)
            lastRecvCounter.set(0)
        }
        guard let session = receiveGeneration.current, header.token == session.token else { return nil }
        let lastRecv = UInt32(truncatingIfNeeded: lastRecvCounter.current())
        let replayed = lastRecv != 0 && header.counter <= lastRecv
        guard !replayed, let plain = try? SessionCrypto.open(
            boxBytes: UnsafeRawBufferPointer(rebasing: datagram[ProtocolConstants.headerSize...]),
            key: session.key,
            direction: .down,
            counter: header.counter,
            token: session.token
        ) else { return nil }
        lastRecvCounter.set(UInt64(header.counter))
        return PacketCodec.parseInnerInPlace(plain)
    }

    /// One opened message, on the receive loop; the return paths post to the
    /// pads' feedback in one hop.
    private func dispatch(_ inner: PacketCodec.InnerMessage) {
        tally.countReceived(inner.msgType)
        let handlers = refreshReceiveHandlers()
        switch inner.msgType {
        case ProtocolConstants.msgHeartbeatAck: acknowledge(inner.payload)
        case ProtocolConstants.msgRumble: route(rumble: inner.payload, through: handlers.feedback)
        case ProtocolConstants.msgLightbar: route(lightbar: inner.payload, through: handlers.feedback)
        case ProtocolConstants.msgTriggerEffects: route(triggerEffects: inner.payload, through: handlers.feedback)
        case ProtocolConstants.msgPlayerLeds: route(playerLeds: inner.payload, through: handlers.feedback)
        case ProtocolConstants.msgSessionClose: close(inner.payload, relay: handlers.sessionClose)
        case ProtocolConstants.msgPointerRefused: handlePointerRefused(inner.payload, relay: handlers.pointerRefused)
        case ProtocolConstants.msgScreenState: handleScreenState(inner.payload, relay: handlers.screenState)
        default: break
        }
    }

    /// The ack pairs with the in-flight ping before the liveness flags flip,
    /// so the round-trip window and the alive tick agree on order. A short,
    /// pre-protocol-1 ack counts for liveness and not for reconcile.
    private func acknowledge(_ payload: Data) {
        recordLatencyAck(nowMs: Self.monotonicNowMs())
        missedAcks.set(0)
        connectionAlive.set(true)
        if let ack = HeartbeatAck.parse(payload) {
            storeHeartbeatAck(ack)
        }
    }

    private func route(rumble payload: Data, through routes: FeedbackRoutes?) {
        guard let command = RumbleCommand.parse(payload) else { return }
        routes?.rumble(
            controllerIndex: command.controllerIndex,
            strong: command.strongMagnitude,
            weak: command.weakMagnitude,
            durationMs: command.durationMs
        )
    }

    private func route(lightbar payload: Data, through routes: FeedbackRoutes?) {
        guard let command = LightbarCommand.parse(payload) else { return }
        routes?.lightbar(controllerIndex: command.controllerIndex, red: command.r, green: command.g, blue: command.b)
    }

    private func route(triggerEffects payload: Data, through routes: FeedbackRoutes?) {
        guard let command = TriggerEffectsCommand.parse(payload) else { return }
        routes?.triggerEffects(controllerIndex: command.controllerIndex, left: command.left, right: command.right)
    }

    private func route(playerLeds payload: Data, through routes: FeedbackRoutes?) {
        guard let command = PlayerLedsCommand.parse(payload) else { return }
        routes?.playerLeds(controllerIndex: command.controllerIndex, player: command.playerNumber)
    }

    /// The reason latches and the session reads dead now: it is already gone
    /// on the satellite, so the alive tick need not wait out the heartbeat.
    private func close(_ payload: Data, relay: (@Sendable (CloseReason) -> Void)?) {
        guard let byte = payload.first else { return }
        sessionCloseReason.set(Int(byte))
        connectionAlive.set(false)
        relay?(CloseReason(rawValue: byte) ?? .shutdown)
    }

    /// Protocol 5 MSG_POINTER_REFUSED (0x0017): latches UIPI refusal state
    /// lock-free and notifies the connection to show or dismiss the banner.
    private func handlePointerRefused(_ payload: Data, relay: (@Sendable (Bool) -> Void)?) {
        guard let command = PointerRefusedCommand.parse(payload) else { return }
        pointerRefused.set(command.isRefused)
        relay?(command.isRefused)
    }

    /// Protocol 6 MSG_SCREEN_STATE (0x0018): forwards the PC's new screen epoch
    /// lock-free so the control plane reads `GET /api/screen`.
    private func handleScreenState(_ payload: Data, relay: (@Sendable (UInt32) -> Void)?) {
        guard let command = ScreenStateCommand.parse(payload) else { return }
        relay?(command.screenEpoch)
    }
}

private let heartbeatLeewayMs = 100
private let receiveTimeoutMs: Int32 = 500
private let receiveJoinSeconds = 1.0

/// Non-blocking close-on-exec wake pipe; returns `(-1, -1)` if creation fails
/// so the receive loop falls back to its socket receive timeout.
private func openWakePipe() -> (readFd: Int32, writeFd: Int32) {
    var fds: (Int32, Int32) = (-1, -1)
    let created = withUnsafeMutablePointer(to: &fds) { pair in
        pair.withMemoryRebound(to: Int32.self, capacity: 2) { Darwin.pipe($0) }
    }
    guard created == 0 else { return (-1, -1) }
    // Best-effort flags: non-blocking write prevents stop from stalling, CLOEXEC prevents fd inheritance.
    _ = fcntl(fds.0, F_SETFL, O_NONBLOCK)
    _ = fcntl(fds.1, F_SETFL, O_NONBLOCK)
    _ = fcntl(fds.0, F_SETFD, FD_CLOEXEC)
    _ = fcntl(fds.1, F_SETFD, FD_CLOEXEC)
    return fds
}
