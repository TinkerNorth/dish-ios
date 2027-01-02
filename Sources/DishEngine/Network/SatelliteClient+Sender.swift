// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation
import Synchronization

/// Control-plane snapshot delivered lock-free in FIFO order to `SatelliteClient`'s
/// single dedicated sender thread via `LockFreeObjectRing`.
struct SendSessionUpdate: Sendable {
    let generation: SessionGeneration?
    let fd: Int32
    let target: SendTarget?
    let resetCounter: Bool
    let placedCounter: UInt64?

    init(
        generation: SessionGeneration?,
        fd: Int32,
        target: SendTarget?,
        resetCounter: Bool,
        placedCounter: UInt64? = nil
    ) {
        self.generation = generation
        self.fd = fd
        self.target = target
        self.resetCounter = resetCounter
        self.placedCounter = placedCounter
    }
}

/// FIFO control-plane item (either a session update or a flush barrier) queued
/// into `sendControlRing` so no update or completion `DispatchGroup` is ever
/// displaced or dropped.
final class SendControlEvent: Sendable {
    let update: SendSessionUpdate?
    let flushTargetPos: Int?
    let done: DispatchGroup?

    init(update: SendSessionUpdate, done: DispatchGroup? = nil) {
        self.update = update
        flushTargetPos = nil
        self.done = done
    }

    init(flushTargetPos: Int, done: DispatchGroup) {
        update = nil
        self.flushTargetPos = flushTargetPos
        self.done = done
    }
}

/// Dedicated lock-free `.userInteractive` UDP sender thread (`ThreadRole.send`)
/// draining `txRing` in FIFO order so every uplink datagram is sealed and
/// transmitted in monotonic counter order with ZERO locks on producers or the
/// sender thread.
extension SatelliteClient {

    /// Starts the single dedicated sender thread if not already running and not
    /// permanently closed. Waits for any prior synchronous stop to finish
    /// draining before spawning a new thread so two sender threads can NEVER
    /// coexist as concurrent consumers of `txRing`.
    @discardableResult
    func ensureSenderLoopStarted() -> Bool {
        while true {
            enum Action {
                case closed
                case alreadyRunning
                case waitDrain
                case spawn
            }
            let action = lifecycleLock.withLock { state -> Action in
                guard !state.permanentlyClosed else { return .closed }
                if sendRunning.load(ordering: .acquiring) {
                    return .alreadyRunning
                }
                if senderActive.load(ordering: .acquiring) {
                    return .waitDrain
                }
                senderActive.store(true, ordering: .releasing)
                sendRunning.store(true, ordering: .releasing)
                sendDrained.enter()
                return .spawn
            }
            switch action {
            case .closed:
                return false
            case .alreadyRunning:
                return true
            case .waitDrain:
                waitForSenderDrain()
            case .spawn:
                spawnSenderThread()
                return true
            }
        }
    }

    private func spawnSenderThread() {
        let drained = sendDrained
        let thread = Thread { [weak self] in
            ThreadRole.send.enterThread()
            self?.sendThreadId.store(Int64(pthread_mach_thread_np(pthread_self())), ordering: .releasing)
            defer {
                self?.sendThreadId.store(0, ordering: .releasing)
                self?.senderActive.store(false, ordering: .releasing)
                drained.leave()
            }
            self?.runSenderLoop()
        }
        thread.name = "dish.satellite.send"
        thread.qualityOfService = Self.receiveQualityOfService
        thread.start()
    }

    func signalSenderLoopStop() {
        sendRunning.store(false, ordering: .releasing)
        wakeSender()
    }

    func waitForSenderDrain() {
        if isOnSendThread || sendDrained.wait(timeout: .now()) == .success {
            return
        }
        blockingRegion("satellite.sendJoin")
        _ = sendDrained.wait(timeout: .now() + senderJoinSeconds)
    }

    func stopSenderLoop() {
        signalSenderLoopStop()
        waitForSenderDrain()
    }

    /// Cold/test helper waiting until all packets enqueued before this call
    /// have been sealed and handed to `sendDatagram`.
    package func flushSends(timeoutSeconds: Double = 2.0) {
        guard sendRunning.load(ordering: .acquiring), !isOnSendThread else { return }
        let targetPos = txRing.enqueuedCount
        let group = DispatchGroup()
        group.enter()
        let event = SendControlEvent(flushTargetPos: targetPos, done: group)
        if !sendControlRing.enqueue(event) {
            group.leave()
            return
        }
        wakeSender()
        blockingRegion("satellite.flushWait")
        _ = group.wait(timeout: .now() + timeoutSeconds)
    }

    /// Writes 1 wake byte into the lifetime-owned wake pipe (closed only in
    /// `deinit`, so concurrent producers can never encounter fd use-after-close).
    func wakeSender() {
        guard sendWakeWriteFd >= 0 else { return }
        var wakeByte: UInt8 = 1
        _ = Darwin.write(sendWakeWriteFd, &wakeByte, 1)
    }

    /// Dekker-ordered wakeup paired with `sleepUntilWoken`'s `.sequentiallyConsistent`
    /// store to `senderSleeping` and check of `txRing.hasPending`.
    func wakeSenderIfSleeping() {
        guard senderSleeping.load(ordering: .sequentiallyConsistent) else { return }
        wakeSender()
    }

    /// Delivers a control-plane generation/fd/counter update in FIFO order to
    /// the sender thread and waits for adoption so re-keys and socket swaps
    /// stay synchronous for callers without losing any completion barrier.
    func postSendControl(_ event: SendControlEvent, waitForApply: Bool) {
        if !sendControlRing.enqueue(event) {
            event.done?.leave()
            return
        }
        wakeSender()
        guard waitForApply, let done = event.done, sendRunning.load(ordering: .acquiring), !isOnSendThread else { return }
        blockingRegion("satellite.sendControlWait")
        _ = done.wait(timeout: .now() + senderJoinSeconds)
    }

    private func runSenderLoop() {
        if sendWakeReadFd >= 0 {
            drainWakePipeBytes(sendWakeReadFd)
        }
        var activeGeneration: SessionGeneration?
        var activeFd: Int32 = -1
        var activeTarget: SendTarget?
        var activeCounter: UInt64 = 0
        var pendingFlushes: [(targetPos: Int, done: DispatchGroup)] = []

        withUnsafeTemporaryAllocation(byteCount: ProtocolConstants.udpDatagramMaxBytes, alignment: 16) { datagram in
            while sendRunning.load(ordering: .acquiring) {
                autoreleasepool {
                    drainControlEvents(
                        generation: &activeGeneration,
                        fd: &activeFd,
                        target: &activeTarget,
                        counter: &activeCounter,
                        pendingFlushes: &pendingFlushes
                    )
                    drainRing(
                        datagram: datagram,
                        generation: activeGeneration,
                        fd: activeFd,
                        target: activeTarget,
                        counter: &activeCounter
                    )
                    completeSatisfiedFlushes(&pendingFlushes)
                    guard sendRunning.load(ordering: .acquiring) else { return }
                    if txRing.hasPending || sendControlRing.hasPending {
                        return
                    }
                    sleepUntilWoken()
                }
            }
            finishSenderLoop(pendingFlushes: &pendingFlushes)
        }
    }

    private func drainControlEvents(
        generation: inout SessionGeneration?,
        fd: inout Int32,
        target: inout SendTarget?,
        counter: inout UInt64,
        pendingFlushes: inout [(targetPos: Int, done: DispatchGroup)]
    ) {
        while let event = sendControlRing.dequeue() {
            if let update = event.update {
                applyControlUpdate(
                    update,
                    done: event.done,
                    generation: &generation,
                    fd: &fd,
                    target: &target,
                    counter: &counter
                )
            } else if let targetPos = event.flushTargetPos, let done = event.done {
                pendingFlushes.append((targetPos: targetPos, done: done))
            } else {
                event.done?.leave()
            }
        }
    }

    private func completeSatisfiedFlushes(_ pendingFlushes: inout [(targetPos: Int, done: DispatchGroup)]) {
        guard !pendingFlushes.isEmpty else { return }
        let dequeued = txRing.dequeuedCount
        var idx = 0
        while idx < pendingFlushes.count {
            if dequeued >= pendingFlushes[idx].targetPos {
                pendingFlushes[idx].done.leave()
                pendingFlushes.remove(at: idx)
            } else {
                idx += 1
            }
        }
    }

    private func finishSenderLoop(pendingFlushes: inout [(targetPos: Int, done: DispatchGroup)]) {
        while let event = sendControlRing.dequeue() {
            event.done?.leave()
        }
        for entry in pendingFlushes {
            entry.done.leave()
        }
        pendingFlushes.removeAll(keepingCapacity: false)
        txRing.drainAndDiscard()
    }

    private func applyControlUpdate(
        _ update: SendSessionUpdate,
        done: DispatchGroup?,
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
            sendCounterWord.store(Int64(bitPattern: placed), ordering: .releasing)
        } else if update.resetCounter {
            counter = 0
            sendCounterWord.store(0, ordering: .releasing)
        }
        done?.leave()
    }

    private func drainRing(
        datagram: UnsafeMutableRawBufferPointer,
        generation: SessionGeneration?,
        fd: Int32,
        target: SendTarget?,
        counter: inout UInt64
    ) {
        while sendRunning.load(ordering: .acquiring) {
            if sendControlRing.hasPending {
                break
            }
            let drained = txRing.dequeue { msgType, inner in
                guard fd >= 0, let target, let generation else { return }
                let nextSeq = counter &+ 1
                guard counter < UInt64(UInt32.max), nextSeq <= UInt64(UInt32.max) else {
                    counter = UInt64(UInt32.max)
                    sendCounterWord.store(Int64(bitPattern: counter), ordering: .releasing)
                    return
                }
                counter = nextSeq
                sendCounterWord.store(Int64(bitPattern: counter), ordering: .releasing)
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

    private func sleepUntilWoken() {
        senderSleeping.store(true, ordering: .sequentiallyConsistent)
        if txRing.hasPending || sendControlRing.hasPending || !sendRunning.load(ordering: .acquiring) {
            senderSleeping.store(false, ordering: .sequentiallyConsistent)
            return
        }
        if sendWakeReadFd >= 0 {
            var pfd = pollfd(fd: sendWakeReadFd, events: Int16(POLLIN), revents: 0)
            blockingRegion("satellite.sendWait")
            _ = Darwin.poll(&pfd, 1, senderIdlePollMs)
            drainWakePipeBytes(sendWakeReadFd)
        }
        senderSleeping.store(false, ordering: .sequentiallyConsistent)
    }

    private func drainWakePipeBytes(_ fd: Int32) {
        withUnsafeTemporaryAllocation(byteCount: 64, alignment: 1) { scratch in
            guard let base = scratch.baseAddress else { return }
            while Darwin.read(fd, base, 64) > 0 {}
        }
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
