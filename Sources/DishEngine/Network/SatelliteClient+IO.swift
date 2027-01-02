// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

/// The socket shell: seal and `sendto`, the heartbeat timer and the receive
/// loop. Framing and the AEAD are `PacketCodec` and `SessionCrypto`.
extension SatelliteClient {

    // MARK: - Lock-free enqueue onto the dedicated UDP sender thread

    /// Enqueue one inner frame into the lock-free MPSC `txRing` on the
    /// caller's thread with ZERO locks, ZERO heap allocations, and ZERO
    /// `sendto`/AEAD work. The dedicated `ThreadRole.send` thread claims the
    /// monotonic counter, seals ChaCha20-Poly1305, and sends non-blocking.
    func sendEncrypted(msgType: UInt16, payloadCount: Int, encode: (UnsafeMutableRawBufferPointer) -> Void) {
        let innerCount = ProtocolConstants.innerHeaderSize + payloadCount
        let datagramCount = ProtocolConstants.headerSize + innerCount + ProtocolConstants.authTagSize
        guard isOpen, datagramCount <= ProtocolConstants.udpDatagramMaxBytes else { return }
        if txRing.enqueue(msgType: msgType, payloadCount: payloadCount, encode: encode) {
            wakeSenderIfSleeping()
        }
    }

    // MARK: - Heartbeat

    /// The 2 s heartbeat (contract §Liveness); the first beat fires at once,
    /// so a fresh session proves the data path without waiting an interval.
    func startHeartbeat() {
        guard !heartbeatRunning.exchange(true, ordering: .acquiringAndReleasing) else { return }
        missedAcks.store(0, ordering: .releasing)
        connectionAlive.store(true, ordering: .releasing)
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
        heartbeatRunning.store(false, ordering: .releasing)
        heartbeatTimer.withLock { slot in
            slot?.cancel()
            slot = nil
        }
    }

    /// The ping clock starts on this beat's own stamp; an in-flight ping
    /// keeps its clock, as `LatencyWindow` decides. Protocol 6 sessions holding
    /// the `screen` grant send `screenEpoch(u32 BE)` in the heartbeat payload.
    private func heartbeatTick() {
        guard heartbeatRunning.load(ordering: .acquiring) else { return }
        if ProtocolConstants.settledSpeaksV6(settledProtocolVersion), screenGranted.load(ordering: .acquiring) {
            let epoch = UInt32(truncatingIfNeeded: lastReadScreenEpoch.load(ordering: .relaxed))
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
        if missedAcks.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue >= Self.heartbeatMissMax {
            connectionAlive.store(false, ordering: .releasing)
        }
    }

    // MARK: - Receive loop

    /// The loop runs on a thread of its own at the pad's quality of service,
    /// with one datagram buffer on that thread's stack for its whole life and
    /// a wake pipe so teardown interrupts `poll` immediately.
    func startReceiveLoop() {
        let wakeReadFd = receiveWakeWrite.withLock { slot -> Int32? in
            guard !receiveRunning.exchange(true, ordering: .acquiringAndReleasing) else { return nil }
            receiveDrained.enter()
            let (readFd, writeFd) = openWakePipe()
            slot = writeFd
            return readFd
        }
        guard let wakeReadFd else { return }
        let drained = receiveDrained
        let thread = Thread { [weak self] in
            ThreadRole.receive.enterThread()
            self?.receiveThreadId.store(Int64(pthread_mach_thread_np(pthread_self())), ordering: .releasing)
            defer {
                self?.receiveThreadId.store(0, ordering: .releasing)
                if wakeReadFd >= 0 {
                    Darwin.close(wakeReadFd)
                }
                drained.leave()
            }
            withUnsafeTemporaryAllocation(byteCount: ProtocolConstants.udpDatagramMaxBytes, alignment: 16) { buffer in
                while let client = self, client.receiveRunning.load(ordering: .acquiring) {
                    let keepRunning = autoreleasepool {
                        client.receiveOne(into: buffer, wakeReadFd: wakeReadFd)
                    }
                    if !keepRunning {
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
            receiveRunning.store(false, ordering: .releasing)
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
            let running = receiveRunning.load(ordering: .acquiring)
            guard ready > 0, running else { return running }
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
        guard let inner = openIncoming(datagram) else {
            dropped.wrappingAdd(1, ordering: .relaxed)
            return
        }
        received.wrappingAdd(1, ordering: .relaxed)
        dispatch(inner)
    }

    /// The header read in place, the token filter, the replay guard, the
    /// AEAD opened in place and bound to the direction, counter and token;
    /// nil for a datagram refused at any step.
    private func openIncoming(_ datagram: UnsafeRawBufferPointer) -> PacketCodec.InnerMessage? {
        guard let header = PacketCodec.parseHeader(datagram) else { return nil }
        if let fresh = generationMail.take() {
            receiveGeneration.replace(with: fresh)
            lastRecvCounter.store(0, ordering: .releasing)
        }
        guard let session = receiveGeneration.current, header.token == session.token else { return nil }
        let lastRecv = UInt32(truncatingIfNeeded: lastRecvCounter.load(ordering: .acquiring))
        let replayed = lastRecv != 0 && header.counter <= lastRecv
        guard !replayed, let plain = try? SessionCrypto.open(
            boxBytes: UnsafeRawBufferPointer(rebasing: datagram[ProtocolConstants.headerSize...]),
            key: session.key,
            direction: .down,
            counter: header.counter,
            token: session.token
        ) else { return nil }
        lastRecvCounter.store(UInt64(header.counter), ordering: .releasing)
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
        case ProtocolConstants.msgSessionMode: handleSessionMode(inner.payload, relay: handlers.sessionMode)
        case ProtocolConstants.msgClipboard: handleClipboard(inner.payload, relay: handlers.clipboard)
        default: break
        }
    }

    /// The ack pairs with the in-flight ping before the liveness flags flip,
    /// so the round-trip window and the alive tick agree on order. A short,
    /// pre-protocol-1 ack counts for liveness and not for reconcile.
    private func acknowledge(_ payload: Data) {
        recordLatencyAck(nowMs: Self.monotonicNowMs())
        missedAcks.store(0, ordering: .releasing)
        connectionAlive.store(true, ordering: .releasing)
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
        routes?.triggerEffects(controllerIndex: command.controllerIndex, left: command.leftBlock, right: command.rightBlock)
    }

    private func route(playerLeds payload: Data, through routes: FeedbackRoutes?) {
        guard let command = PlayerLedsCommand.parse(payload) else { return }
        routes?.playerLeds(controllerIndex: command.controllerIndex, player: command.playerNumber)
    }

    /// The reason latches and the session reads dead now: it is already gone
    /// on the satellite, so the alive tick need not wait out the heartbeat.
    private func close(_ payload: Data, relay: (@Sendable (CloseReason) -> Void)?) {
        guard let byte = payload.first else { return }
        sessionCloseReason.store(Int(byte), ordering: .releasing)
        connectionAlive.store(false, ordering: .releasing)
        relay?(CloseReason(rawValue: byte) ?? .shutdown)
    }

    /// Protocol 5 MSG_POINTER_REFUSED (0x0017): latches UIPI refusal state
    /// lock-free and notifies the connection to show or dismiss the banner.
    private func handlePointerRefused(_ payload: Data, relay: (@Sendable (Bool) -> Void)?) {
        guard let command = PointerRefusedCommand.parse(payload) else { return }
        pointerRefused.store(command.isRefused, ordering: .releasing)
        relay?(command.isRefused)
    }

    /// Protocol 6 MSG_SCREEN_STATE (0x0018): forwards the PC's new screen epoch
    /// lock-free so the control plane reads `GET /api/screen`.
    private func handleScreenState(_ payload: Data, relay: (@Sendable (UInt32) -> Void)?) {
        guard let command = ScreenStateCommand.parse(payload) else { return }
        relay?(command.screenEpoch)
    }

    /// Protocol 7 MSG_SESSION_MODE (0x0020): forwards host Game/Desktop mode switch lock-free.
    private func handleSessionMode(_ payload: Data, relay: (@Sendable (Protocol7Wire.SessionModeMessage) -> Void)?) {
        guard let msg = Protocol7Wire.parseSessionMode(payload) else { return }
        relay?(msg)
    }

    /// Protocol 7 MSG_CLIPBOARD (0x001F): forwards host clipboard chunk lock-free.
    private func handleClipboard(_ payload: Data, relay: (@Sendable (Protocol7Wire.ClipboardChunk) -> Void)?) {
        guard let chunk = Protocol7Wire.parseClipboard(payload) else { return }
        relay?(chunk)
    }
}

private let heartbeatLeewayMs = 100
private let receiveTimeoutMs: Int32 = 500
private let receiveTimeoutUs: Int32 = 500_000
private let receiveJoinSeconds = 1.0

/// DSCP EF (Expedited Forwarding), every client's `IP_TOS`.
let dscpExpeditedForwarding: Int32 = 0xB8

/// A UDP socket with DSCP EF, WMM AC_VO (`SO_NET_SERVICE_TYPE`), no SIGPIPE
/// and a 500 ms receive timeout; nil when the system refuses one.
func openSocket() -> Int32? {
    let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    guard fd >= 0 else { return nil }
    var tos: Int32 = dscpExpeditedForwarding
    var serviceType = Int32(NET_SERVICE_TYPE_VO)
    var one: Int32 = 1
    var timeout = timeval(tv_sec: 0, tv_usec: receiveTimeoutUs)
    let intSize = socklen_t(MemoryLayout<Int32>.size)
    _ = setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, intSize)
    _ = setsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &serviceType, intSize)
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, intSize)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    return fd
}

private func openWakePipe() -> (readFd: Int32, writeFd: Int32) {
    openNonBlockingWakePipe()
}
