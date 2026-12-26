// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation
import Synchronization

/// The encrypted UDP data plane to one satellite session (contract §Crypto,
/// §Liveness): one raw POSIX socket, the session key and token, counters
/// from 1 per direction, the replay guard, the heartbeat and the receive
/// loop. Streams only; topology rides REST. The key is the HKDF-derived
/// session key: the pairing key never reaches this class.
///
/// Nothing on the send or receive path takes a lock. Hot senders enqueue
/// pre-framed inner bytes into the bounded lock-free MPSC `txRing` and wake
/// the dedicated `.userInteractive` sender thread (`ThreadRole.send`), which
/// alone claims monotonic counters, seals ChaCha20-Poly1305 AEAD, and issues
/// non-blocking `sendto(..., MSG_DONTWAIT)` calls. Re-keys and socket changes
/// hand off to the sender and receive loops through lock-free mailboxes. Every
/// field is an atomic word, a lock-free ring, a mailbox, a tracked cold lock,
/// or a `let`, so the client is `Sendable` with nothing promised past the
/// compiler, and it is the `PadSink` a bound pad's feed sends to.
package final class SatelliteClient: Sendable {

    static let heartbeatIntervalMs = ProtocolConstants.heartbeatIntervalMs
    static let heartbeatMissMax = ProtocolConstants.heartbeatMissMax
    /// The receive and send threads' class: the pads' own, so return paths,
    /// acks, and uplinks never queue behind lower work.
    static let receiveQualityOfService = QualityOfService.userInteractive

    // MARK: - Lock-free outbound TX ring & dedicated sender thread

    struct LifecycleState: Sendable {
        var senderStarted = false
        var materialGeneration: SessionGeneration?
        var materialCounter: UInt64 = 0
    }

    let txRing = OutboundTxRing()
    let sendControlMail = Mailbox<SendSessionUpdate>()
    let flushMail = Mailbox<FlushBarrier>()
    let sendRunning = AtomicBool(false)
    let senderSleeping = AtomicBool(false)
    let sendDrained = DispatchGroup()
    let sendThreadId = AtomicWord(0)
    let sendWakeWriteFd = AtomicWord(-1)
    let flushTargetPos = AtomicWord(0)
    /// Cold lifecycle lock guarding socket open/close and test-only material draws;
    /// NEVER touched by `sendEncrypted`, `ThreadRole.send`, or `ThreadRole.receive`.
    let lifecycleLock = TrackedLock(LifecycleState(), "satellite.lifecycle")
    /// The socket fd, −1 when closed.
    private let fdWord = AtomicWord(-1)
    /// Monotonic socket generation incremented on every new fd installed so an
    /// async teardown can never retire a freshly reopened fd.
    private let socketGeneration = AtomicWord(0)
    /// `SendTarget.packed`, zero while closed.
    private let targetWord = AtomicWord()
    /// The last counter claimed by the sender thread, read anywhere by the
    /// re-key poll.
    let sendCounterWord = AtomicWord()
    /// The settled version, which picks the 0x000C shape.
    private let protocolVersionWord = AtomicWord(Int64(ProtocolConstants.protocolVersionWhenAbsent))
    /// The datagram's way out: `sendto`, or a test's stand-in.
    let sendDatagram: SocketSend

    // MARK: - The receive loop's

    /// Each new generation, for the receive loop.
    let generationMail = Mailbox<SessionGeneration>()
    /// Owned by the receive loop: the generation it opens datagrams under.
    let receiveGeneration = ReaderHeld<SessionGeneration>()
    /// The highest counter successfully opened, so a forged header cannot
    /// advance it; the first packet is exempt while it is zero.
    let lastRecvCounter = AtomicCounter()
    /// Datagrams opened this session, and datagrams refused (a bad header,
    /// another token, a replay, a failed AEAD): Diagnostics reads both.
    let received = AtomicCounter()
    let dropped = AtomicCounter()
    /// Datagrams sent and opened this session by message kind: the support
    /// file reads them.
    let tally = WireTally()
    let receiveRunning = AtomicBool(false)
    /// Balances the receive loop, so `closeSocket` can join it before the fd closes.
    let receiveDrained = DispatchGroup()
    /// Mach thread port of the active receive loop (`0` while stopped) so
    /// `waitForReceiveDrain()` / `deinit` never deadlocks if triggered on it.
    let receiveThreadId = AtomicWord(0)
    /// Write end of the wake pipe while the receive loop is running; −1 when stopped.
    let receiveWakeWrite = Mutex<Int32>(-1)
    private let handlerSet = TrackedLock(ReceiveHandlers(), "satellite.handlers")
    private let handlerMail = Mailbox<ReceiveHandlersBox>()
    /// Owned by the receive loop: the set it calls, refreshed from the mail.
    let receiveHandlers = ReaderHeld<ReceiveHandlersBox>()

    // MARK: - Liveness

    let heartbeatRunning = AtomicBool(false)
    let heartbeatQueue = ThreadRole.heartbeat.queue(label: "dish.satellite.heartbeat", qos: .userInteractive)
    let heartbeatTimer = Mutex<(any DispatchSourceTimer)?>(nil)
    /// Consecutive unacknowledged heartbeats: bumped by the heartbeat,
    /// zeroed by the receive loop.
    let missedAcks = AtomicInt(0)
    /// Read by the connection's alive tick.
    let connectionAlive = AtomicBool(true)
    /// The latest enriched ack packed in one word, zero while none.
    private let heartbeatAckWord = AtomicWord()
    /// The close-notify reason byte, −1 while none; reset by a new generation.
    let sessionCloseReason = AtomicInt(-1)
    /// Protocol 5 Windows UIPI pointer refusal state (`0x0017`); reset per generation.
    let pointerRefused = AtomicBool(false)
    /// Protocol 5 session-scoped mouse-control grant (`PUT /api/connections`);
    /// gates `MSG_POINTER (0x0016)` lock-free on the send path.
    let mouseControlGranted = AtomicBool(false)
    /// Protocol 6 `screen` grant: switches `MSG_HEARTBEAT` to carry the 4-byte `screenEpoch`.
    let screenGranted = AtomicBool(false)
    /// Protocol 6 screen epoch last read from `GET /api/screen` (0 before first read).
    let lastReadScreenEpoch = AtomicWord(0)
    /// The heartbeat arms the ping clock and the main actor reads the
    /// window, under the lock; the receive loop only leaves an ack's time.
    private let latency = TrackedLock(LatencyWindow(), "satellite.latency")
    /// An ack's arrival time the window has not paired yet, zero while none.
    private let pendingAckMs = AtomicWord()

    package init(sendDatagram: @escaping SocketSend = systemSend) {
        self.sendDatagram = sendDatagram
    }

    deinit {
        stopHeartbeat()
        if isOnSendThread {
            signalSenderLoopStop()
        } else {
            stopSenderLoop()
        }
        if isOnReceiveThread {
            signalReceiveLoopStop()
            retireSocket()
        } else {
            stopReceiveLoop()
            retireSocket()
        }
    }

    var isOnReceiveThread: Bool {
        let tid = receiveThreadId.load()
        return tid != 0 && tid == Int64(pthread_mach_thread_np(pthread_self()))
    }

    var isOnSendThread: Bool {
        let tid = sendThreadId.load()
        return tid != 0 && tid == Int64(pthread_mach_thread_np(pthread_self()))
    }

    // MARK: - Handlers

    /// The return paths' routes, posted whole to the receive loop.
    func setFeedbackRoutes(_ routes: FeedbackRoutes?) {
        updateHandlers { $0.feedback = routes }
    }

    /// Called on the receive loop for an authenticated close-notify; an
    /// unknown future reason byte reads as `.shutdown`.
    func setSessionCloseHandler(_ handler: (@Sendable (CloseReason) -> Void)?) {
        updateHandlers { $0.sessionClose = handler }
    }

    /// Called on the receive loop when MSG_POINTER_REFUSED (0x0017) flips UIPI state.
    func setPointerRefusedHandler(_ handler: (@Sendable (Bool) -> Void)?) {
        updateHandlers { $0.pointerRefused = handler }
    }

    /// Called on the receive loop when MSG_SCREEN_STATE (0x0018) carries a new screen epoch.
    func setScreenStateHandler(_ handler: (@Sendable (UInt32) -> Void)?) {
        updateHandlers { $0.screenState = handler }
    }

    var hasFeedbackRoutes: Bool {
        handlerSet.withLock { $0.feedback != nil }
    }

    private func updateHandlers(_ change: @Sendable (inout ReceiveHandlers) -> Void) {
        let mail = handlerMail
        handlerSet.withLock { handlers in
            change(&handlers)
            mail.post(ReceiveHandlersBox(handlers))
        }
    }

    /// The receive loop's step before a dispatch: one relaxed load while no
    /// handler changed.
    func refreshReceiveHandlers() -> ReceiveHandlers {
        if let fresh = handlerMail.take() {
            receiveHandlers.replace(with: fresh)
        }
        return receiveHandlers.current?.handlers ?? ReceiveHandlers()
    }

    // MARK: - Lifecycle

    /// Install a session PUT's material: aim the socket at `host:udpPort`
    /// (kept when unchanged, the re-key path), swap in the token and the
    /// derived key, and restart the counters, the replay guard, liveness, the
    /// ack snapshot, the close latch and the latency window. False, leaving
    /// the client closed, when the socket cannot be aimed there. An endpoint
    /// change stops and joins the loops before the old fd closes; the caller
    /// starts them again.
    @discardableResult
    func setConnectionParams(
        host: String,
        udpPort: UInt16,
        token: UInt32,
        sessionKey: SymmetricKey,
        protocolVersion: Int = ProtocolConstants.protocolVersionWhenAbsent
    ) -> Bool {
        guard let target = SendTarget.resolve(host: host, udpPort: udpPort) else { return false }
        return setConnectionParams(target: target, token: token, sessionKey: sessionKey, protocolVersion: protocolVersion)
    }

    /// Async variant for `@MainActor` callers: resolves hostnames off the main
    /// actor before installing the socket target and session material.
    @discardableResult
    func setConnectionParamsAsync(
        host: String,
        udpPort: UInt16,
        token: UInt32,
        sessionKey: SymmetricKey,
        protocolVersion: Int = ProtocolConstants.protocolVersionWhenAbsent
    ) async -> Bool {
        guard let target = await SendTarget.resolveAsync(host: host, udpPort: udpPort) else { return false }
        return setConnectionParams(target: target, token: token, sessionKey: sessionKey, protocolVersion: protocolVersion)
    }

    @discardableResult
    func setConnectionParams(
        target: SendTarget,
        token: UInt32,
        sessionKey: SymmetricKey,
        protocolVersion: Int = ProtocolConstants.protocolVersionWhenAbsent
    ) -> Bool {
        guard ensureSocket(target) else { return false }
        let fresh = SessionGeneration(key: sessionKey, token: token)
        ensureSenderLoopStarted()
        let fd = Int32(truncatingIfNeeded: fdWord.load())
        lifecycleLock.withLock { state in
            state.materialGeneration = fresh
            state.materialCounter = 0
        }
        let applied = DispatchSemaphore(value: 0)
        postSendControl(
            SendSessionUpdate(generation: fresh, fd: fd, target: target, resetCounter: true, done: applied),
            waitForApply: true
        )
        protocolVersionWord.store(Int64(protocolVersion))
        generationMail.post(fresh)
        lastRecvCounter.set(0)
        received.reset()
        dropped.reset()
        tally.reset()
        missedAcks.set(0)
        connectionAlive.set(true)
        heartbeatAckWord.store(0)
        sessionCloseReason.set(-1)
        pointerRefused.set(false)
        mouseControlGranted.set(false)
        screenGranted.set(false)
        lastReadScreenEpoch.store(0)
        let pending = pendingAckMs
        latency.withLock { window in
            pending.store(0)
            window.reset()
        }
        return true
    }

    func closeSocket() {
        stopHeartbeat()
        stopSenderLoop()
        stopReceiveLoop()
        retireSocket()
    }

    /// Non-blocking teardown for `@MainActor` disconnect and backgrounding:
    /// halts sends, heartbeat, and wakes both sender and receive loops
    /// synchronously, then joins both threads and closes only the captured
    /// retiring fd on a background queue so same-instance reuse can never
    /// close a new fd.
    func closeSocketAsync() {
        stopHeartbeat()
        let (retiringFd, retiringGen) = lifecycleLock.withLock { _ -> (Int32, Int64) in
            targetWord.store(0)
            return (Int32(truncatingIfNeeded: fdWord.load()), socketGeneration.load())
        }
        signalSenderLoopStop()
        signalReceiveLoopStop()
        satelliteTeardownQueue.async {
            self.joinAndRetireSocket(expectedFd: retiringFd, expectedGeneration: retiringGen)
        }
    }

    private func joinAndRetireSocket(expectedFd: Int32, expectedGeneration: Int64) {
        waitForSenderDrain()
        waitForReceiveDrain()
        let retired = lifecycleLock.withLock { _ -> Int32 in
            guard socketGeneration.load() == expectedGeneration,
                  Int32(truncatingIfNeeded: fdWord.load()) == expectedFd else { return -1 }
            targetWord.store(0)
            return Int32(truncatingIfNeeded: fdWord.exchange(-1))
        }
        if retired >= 0 {
            close(retired)
        }
    }

    private func retireSocket() {
        let retired = lifecycleLock.withLock { _ -> Int32 in
            targetWord.store(0)
            socketGeneration.fetchAdd(1)
            return Int32(truncatingIfNeeded: fdWord.exchange(-1))
        }
        if retired >= 0 {
            close(retired)
        }
    }

    /// Open, or keep, the socket aimed at `target`: DSCP EF, no SIGPIPE and a
    /// 500 ms receive timeout, as the sibling clients set them.
    private func ensureSocket(_ target: SendTarget) -> Bool {
        let (alreadyAimed, replacing) = lifecycleLock.withLock { _ -> (Bool, Bool) in
            let open = fdWord.load() >= 0
            let same = open && SendTarget(packed: targetWord.load()) == target
            return (same, open && !same)
        }
        if alreadyAimed {
            return true
        }
        guard let fd = openSocket() else { return false }
        if replacing {
            closeSocket()
        }
        let stale = lifecycleLock.withLock { _ -> Int32 in
            targetWord.store(target.packed)
            socketGeneration.fetchAdd(1)
            return Int32(truncatingIfNeeded: fdWord.exchange(Int64(fd)))
        }
        if stale >= 0 {
            close(stale)
        }
        return true
    }

    /// Whether the socket is open and aimed.
    var isOpen: Bool {
        fdWord.load() >= 0 && targetWord.load() != 0
    }

    /// The fd the receive loop reads, which `closeSocket` joins before the
    /// fd closes.
    var receiveFd: Int32 {
        Int32(truncatingIfNeeded: fdWord.load())
    }

    /// Cold test helper verifying re-key atomicity of generation + sequence
    /// swaps without touching the hot send path.
    func nextSendMaterial() -> (token: UInt32, sequence: UInt64)? {
        lifecycleLock.withLock { state in
            guard let generation = state.materialGeneration else { return nil }
            state.materialCounter &+= 1
            return (generation.token, state.materialCounter)
        }
    }

    // MARK: - Snapshots for the alive tick

    /// The latest enriched heartbeat ack, nil before the first this session.
    func heartbeatAckSnapshot() -> HeartbeatAck? {
        HeartbeatAck(packed: heartbeatAckWord.load())
    }

    func storeHeartbeatAck(_ ack: HeartbeatAck) {
        heartbeatAckWord.store(ack.packed)
    }

    /// The last counter used, clamped: past exhaustion the re-key poll keeps
    /// reading "re-PUT needed", never wraps back under the threshold.
    var sendCounter: UInt32 {
        UInt32(clamping: UInt64(bitPattern: sendCounterWord.load()))
    }

    /// Places the send counter on the sender thread: production only restarts
    /// it; tests place it near a threshold without billions of sends.
    func placeSendCounter(_ value: UInt64) {
        let fd = Int32(truncatingIfNeeded: fdWord.load())
        let target = SendTarget(packed: targetWord.load())
        if sendRunning.get(), !isOnSendThread {
            let applied = DispatchSemaphore(value: 0)
            postSendControl(
                SendSessionUpdate(generation: nil, fd: fd, target: target, resetCounter: false, placedCounter: value, done: applied),
                waitForApply: true
            )
        } else {
            sendCounterWord.store(Int64(bitPattern: value))
        }
    }

    var settledProtocolVersion: Int {
        Int(protocolVersionWord.loadRelaxed())
    }

    /// The median heartbeat round trip halved and the samples behind it; nil
    /// until the first paired ack.
    func latencySnapshot() -> (p50OneWayMs: Double?, samples: Int) {
        let pending = pendingAckMs
        return latency.withLock { window in
            pairPendingAck(pending, into: &window)
            return (window.p50OneWayMs(), window.sampleCount)
        }
    }

    /// The round trips the Diagnostics page shows beside the one-way figure.
    func latencySummary() -> LatencySummary {
        let pending = pendingAckMs
        return latency.withLock { window in
            pairPendingAck(pending, into: &window)
            return window.summary()
        }
    }

    /// Stamp the single-in-flight ping clock; the loss reclaim and the
    /// never-overwrite rule live in `LatencyWindow`.
    func armLatencyPing(nowMs: Int64) {
        let pending = pendingAckMs
        latency.withLock { window in
            pairPendingAck(pending, into: &window)
            window.armPing(nowMs: nowMs)
        }
    }

    /// An arriving ack, on the receive loop: its time waits for the next
    /// holder of the window. An ack already waiting keeps its time, and this
    /// one finds its ping consumed, as the window decides.
    func recordLatencyAck(nowMs: Int64) {
        // A refused exchange is an ack already waiting, which keeps its time.
        _ = pendingAckMs.compareExchange(expected: 0, desired: max(nowMs, 1))
    }

    /// Monotonic milliseconds for the latency clock, never 0 in practice, so
    /// the window's 0 sentinel stays free.
    static func monotonicNowMs() -> Int64 {
        Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000_000)
    }
}

/// Pairs the ack the receive loop left, if any; the caller holds the window's lock.
private func pairPendingAck(_ pending: AtomicWord, into window: inout LatencyWindow) {
    let ackMs = pending.exchange(0)
    if ackMs != 0 {
        window.ackReceived(nowMs: ackMs)
    }
}

/// A UDP socket with DSCP EF, no SIGPIPE and a 500 ms receive timeout; nil
/// when the system refuses one.
private func openSocket() -> Int32? {
    let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    guard fd >= 0 else { return nil }
    var tos: Int32 = dscpExpeditedForwarding
    var one: Int32 = 1
    var timeout = timeval(tv_sec: 0, tv_usec: receiveTimeoutUs)
    let intSize = socklen_t(MemoryLayout<Int32>.size)
    // Best-effort, as on the sibling clients: a Wi-Fi driver may strip the
    // TOS byte without failing the call, and the receive timeout only paces
    // the loop's checks.
    _ = setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, intSize)
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, intSize)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    return fd
}

/// DSCP EF (Expedited Forwarding), every client's `IP_TOS`.
let dscpExpeditedForwarding: Int32 = 0xB8

private let receiveTimeoutUs: Int32 = 500_000
private let satelliteTeardownQueue = DispatchQueue(label: "com.tinkernorth.dish.satellite.teardown", qos: .userInitiated)
