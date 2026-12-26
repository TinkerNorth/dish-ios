// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

/// Control-plane snapshot delivered lock-free to `SatelliteClient`'s single
/// dedicated sender thread via `Mailbox`.
final class SendSessionUpdate: Sendable {
    let generation: SessionGeneration?
    let fd: Int32
    let target: SendTarget?
    let resetCounter: Bool
    let placedCounter: UInt64?
    let done: DispatchSemaphore?

    init(
        generation: SessionGeneration?,
        fd: Int32,
        target: SendTarget?,
        resetCounter: Bool,
        placedCounter: UInt64? = nil,
        done: DispatchSemaphore? = nil
    ) {
        self.generation = generation
        self.fd = fd
        self.target = target
        self.resetCounter = resetCounter
        self.placedCounter = placedCounter
        self.done = done
    }
}

/// Dedicated lock-free `.userInteractive` UDP sender thread (`ThreadRole.send`)
/// draining `txRing` in FIFO order so every uplink datagram is sealed and
/// transmitted in monotonic counter order with ZERO locks on producers or the
/// sender thread.
extension SatelliteClient {

    func ensureSenderLoopStarted() {
        let readFd = lifecycleLock.withLock { state -> Int32? in
            guard !sendRunning.getAndSet(true) else { return nil }
            sendDrained.enter()
            let (readFd, writeFd) = openNonBlockingWakePipe()
            sendWakeWriteFd.store(Int64(writeFd))
            state.senderStarted = true
            return readFd
        }
        guard let readFd else { return }
        let drained = sendDrained
        let threadIdWord = sendThreadId
        let thread = Thread { [weak self] in
            ThreadRole.send.enterThread()
            threadIdWord.store(Int64(pthread_mach_thread_np(pthread_self())))
            defer {
                threadIdWord.store(0)
                if readFd >= 0 {
                    Darwin.close(readFd)
                }
                drained.leave()
            }
            self?.runSenderLoop(wakeReadFd: readFd)
        }
        thread.name = "dish.satellite.send"
        thread.qualityOfService = Self.receiveQualityOfService
        thread.start()
    }

    func signalSenderLoopStop() {
        sendRunning.set(false)
        wakeSender()
    }

    func waitForSenderDrain() {
        if isOnSendThread || sendDrained.wait(timeout: .now()) == .success {
            closeSendWakeWriteFd()
            return
        }
        blockingRegion("satellite.sendJoin")
        _ = sendDrained.wait(timeout: .now() + senderJoinSeconds)
        closeSendWakeWriteFd()
    }

    func stopSenderLoop() {
        signalSenderLoopStop()
        waitForSenderDrain()
    }

    func closeSendWakeWriteFd() {
        let fd = Int32(truncatingIfNeeded: sendWakeWriteFd.exchange(-1))
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    /// Cold/test helper waiting until all packets enqueued before this call
    /// have been sealed and handed to `sendDatagram`.
    package func flushSends(timeoutSeconds: Double = 2.0) {
        guard sendRunning.get(), !isOnSendThread else { return }
        let targetPos = txRing.enqueuedCount
        let sem = DispatchSemaphore(value: 0)
        flushTargetPos.store(Int64(targetPos))
        flushMail.post(FlushBarrier(targetPos: targetPos, semaphore: sem))
        wakeSender()
        _ = sem.wait(timeout: .now() + timeoutSeconds)
    }

    func wakeSender() {
        let fd = Int32(truncatingIfNeeded: sendWakeWriteFd.load())
        guard fd >= 0 else { return }
        var wakeByte: UInt8 = 1
        _ = Darwin.write(fd, &wakeByte, 1)
    }

    func wakeSenderIfSleeping() {
        guard senderSleeping.get() else { return }
        wakeSender()
    }

    /// Delivers a control-plane generation/fd/counter update to the sender
    /// thread and waits for the thread to adopt it before returning so
    /// re-keys and socket swaps stay synchronous for callers.
    func postSendControl(_ update: SendSessionUpdate, waitForApply: Bool) {
        sendControlMail.post(update)
        wakeSender()
        guard waitForApply, let sem = update.done, sendRunning.get(), !isOnSendThread else { return }
        _ = sem.wait(timeout: .now() + senderJoinSeconds)
    }

    private func runSenderLoop(wakeReadFd: Int32) {
        var activeGeneration: SessionGeneration?
        var activeFd: Int32 = -1
        var activeTarget: SendTarget?
        var activeCounter: UInt64 = 0
        var activeFlush: FlushBarrier?

        withUnsafeTemporaryAllocation(byteCount: ProtocolConstants.udpDatagramMaxBytes, alignment: 16) { datagram in
            while sendRunning.get() {
                autoreleasepool {
                    if let update = sendControlMail.take() {
                        applyControlUpdate(
                            update,
                            generation: &activeGeneration,
                            fd: &activeFd,
                            target: &activeTarget,
                            counter: &activeCounter
                        )
                    }
                    drainRing(
                        datagram: datagram,
                        generation: activeGeneration,
                        fd: activeFd,
                        target: activeTarget,
                        counter: &activeCounter
                    )
                    if let barrier = flushMail.take() {
                        activeFlush?.semaphore.signal()
                        activeFlush = barrier
                    }
                    if let barrier = activeFlush, txRing.dequeuedCount >= barrier.targetPos {
                        barrier.semaphore.signal()
                        activeFlush = nil
                    }
                    guard sendRunning.get() else { return }
                    if txRing.hasPending || sendControlMail.hasMail || flushMail.hasMail {
                        return
                    }
                    sleepUntilWoken(wakeReadFd: wakeReadFd)
                }
            }
            finishSenderLoop(activeFlush: activeFlush)
        }
    }

    private func finishSenderLoop(activeFlush: FlushBarrier?) {
        if let update = sendControlMail.take() {
            update.done?.signal()
        }
        if let barrier = activeFlush ?? flushMail.take() {
            barrier.semaphore.signal()
        }
        txRing.drainAndDiscard()
    }

    private func applyControlUpdate(
        _ update: SendSessionUpdate,
        generation: inout SessionGeneration?,
        fd: inout Int32,
        target: inout SendTarget?,
        counter: inout UInt64
    ) {
        if let freshGen = update.generation {
            generation = freshGen
        }
        fd = update.fd
        target = update.target
        if let placed = update.placedCounter {
            counter = placed
            sendCounterWord.store(Int64(bitPattern: placed))
        } else if update.resetCounter {
            counter = 0
            sendCounterWord.store(0)
        }
        update.done?.signal()
    }

    private func drainRing(
        datagram: UnsafeMutableRawBufferPointer,
        generation: SessionGeneration?,
        fd: Int32,
        target: SendTarget?,
        counter: inout UInt64
    ) {
        while sendRunning.get() {
            if sendControlMail.hasMail {
                break
            }
            let drained = txRing.dequeue { msgType, inner in
                guard fd >= 0, let target, let generation else { return }
                let nextSeq = counter &+ 1
                guard counter < UInt64(UInt32.max), nextSeq <= UInt64(UInt32.max) else {
                    counter = UInt64(UInt32.max)
                    sendCounterWord.store(Int64(bitPattern: counter))
                    return
                }
                counter = nextSeq
                sendCounterWord.store(Int64(bitPattern: counter))
                let wireCounter = UInt32(nextSeq)
                let box = UnsafeMutableRawBufferPointer(rebasing: datagram[ProtocolConstants.headerSize...])
                guard let sealed = try? SessionCrypto.seal(
                    inner,
                    into: box,
                    key: generation.key,
                    direction: .up,
                    counter: wireCounter,
                    token: generation.token
                ) else { return }
                PacketCodec.writeHeader(token: generation.token, counter: wireCounter, into: datagram)
                var address = target.sockaddr
                blockingRegion("satellite.sendto")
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
                tally.countSent(msgType)
            }
            if !drained {
                break
            }
        }
    }

    private func sleepUntilWoken(wakeReadFd: Int32) {
        senderSleeping.set(true)
        if txRing.hasPending || sendControlMail.hasMail || flushMail.hasMail || !sendRunning.get() {
            senderSleeping.set(false)
            return
        }
        if wakeReadFd >= 0 {
            var pfd = pollfd(fd: wakeReadFd, events: Int16(POLLIN), revents: 0)
            blockingRegion("satellite.sendWait")
            _ = Darwin.poll(&pfd, 1, senderIdlePollMs)
            drainWakePipeBytes(wakeReadFd)
        }
        senderSleeping.set(false)
    }

    private func drainWakePipeBytes(_ fd: Int32) {
        withUnsafeTemporaryAllocation(byteCount: 64, alignment: 1) { scratch in
            guard let base = scratch.baseAddress else { return }
            while Darwin.read(fd, base, 64) > 0 {}
        }
    }
}

/// Barrier used by `flushSends()` to await drain of already-enqueued slots.
final class FlushBarrier: Sendable {
    let targetPos: Int
    let semaphore: DispatchSemaphore

    init(targetPos: Int, semaphore: DispatchSemaphore) {
        self.targetPos = targetPos
        self.semaphore = semaphore
    }
}

/// Non-blocking close-on-exec wake pipe shared by sender and receive threads.
func openNonBlockingWakePipe() -> (readFd: Int32, writeFd: Int32) {
    var fds: (Int32, Int32) = (-1, -1)
    let created = withUnsafeMutablePointer(to: &fds) { pair in
        pair.withMemoryRebound(to: Int32.self, capacity: 2) { Darwin.pipe($0) }
    }
    guard created == 0 else { return (-1, -1) }
    _ = fcntl(fds.0, F_SETFL, O_NONBLOCK)
    _ = fcntl(fds.1, F_SETFL, O_NONBLOCK)
    _ = fcntl(fds.0, F_SETFD, FD_CLOEXEC)
    _ = fcntl(fds.1, F_SETFD, FD_CLOEXEC)
    _ = fcntl(fds.1, F_SETNOSIGPIPE, 1)
    return fds
}

private let senderJoinSeconds = 1.0
private let senderIdlePollMs: Int32 = 100
