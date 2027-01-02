// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

/// Dedicated lock-free ENet event loop for `MoonlightControlSession`.
/// Owns `EnetClient` solely on its stack so `.input`, `.send`, `.moonlightUdp`,
/// `.heartbeat`, and `.feedback` take ZERO tracked locks.
extension MoonlightControlSession {

    struct EnetLoopState {
        var enet: EnetClient
        var state = State.idle
        var lastPingMs: Int64 = 0
        var handshake: CheckedContinuation<Bool, Never>?
        var handshakeDeadlineMs: Int64 = 0
        var nextHandshakePollMs: Int64 = 0
    }

    func runEnetLoop() {
        var loop = EnetLoopState(enet: EnetClient(connectData: connectData, now: now, random: random))
        var keepRunning = true

        while keepRunning {
            autoreleasepool {
                while let command = commandRing.dequeue() {
                    if !handleCommand(command, loop: &loop) {
                        keepRunning = false
                        break
                    }
                }
                if keepRunning {
                    checkHandshakeProgress(&loop)
                    publishStats(from: loop.enet)
                    if !commandRing.hasPending, !loopStopped.load(ordering: .acquiring) {
                        sleepUntilWoken(pollMs: loop.handshake != nil ? 25 : 100)
                    }
                }
            }
        }
        drainRemainingOnExit(&loop)
    }

    private func handleCommand(_ command: EnetCommand, loop: inout EnetLoopState) -> Bool {
        switch command.payload {
        case let .connect(continuation):
            beginConnect(continuation, loop: &loop)
            return true
        case let .sendOne(sealed):
            if loop.state == .connected, let datagram = loop.enet.sendReliable(sealed) {
                transport.send(datagram)
            }
            return true
        case let .sendPair(firstSealed, secondSealed):
            if loop.state == .connected {
                if let first = loop.enet.sendReliable(firstSealed) {
                    transport.send(first)
                }
                if let second = loop.enet.sendReliable(secondSealed) {
                    transport.send(second)
                }
            }
            return true
        case let .datagram(datagram):
            handleDatagram(datagram, loop: &loop)
            return true
        case .tick:
            tickQueued.store(false, ordering: .releasing)
            handleTick(&loop)
            return true
        case let .stop(termination):
            handleStop(termination: termination, loop: &loop)
            return false
        case let .flush(group):
            group.leave()
            return true
        }
    }

    private func beginConnect(_ continuation: CheckedContinuation<Bool, Never>, loop: inout EnetLoopState) {
        enter(.connecting, loop: &loop)
        loop.handshake = continuation
        let start = now()
        loop.handshakeDeadlineMs = start + Self.handshakeTimeoutMs
        loop.nextHandshakePollMs = start + Self.handshakePollMs
        transport.send(loop.enet.connect())
    }

    private func handleStop(termination: Data?, loop: inout EnetLoopState) {
        if loop.state == .connected, let termination, let datagram = loop.enet.sendReliable(termination) {
            transport.send(datagram)
        }
        if let disconnect = loop.enet.disconnect() {
            transport.send(disconnect)
        }
        enter(.closed, loop: &loop)
        let pending = loop.handshake
        loop.handshake = nil
        pending?.resume(returning: false)
    }

    private func handleDatagram(_ datagram: Data, loop: inout EnetLoopState) {
        let acks = loop.enet.onDatagram(datagram)
        if let rtt = loop.enet.roundTripMs {
            cachedRoundTripMs.store(Int(rtt), ordering: .releasing)
        }
        let payloads = loop.enet.takeReceived()
        if loop.state == .connecting, loop.enet.state == .connected || loop.enet.state == .disconnected {
            settleHandshake(connected: loop.enet.state == .connected, loop: &loop)
        }
        for ack in acks {
            transport.send(ack)
        }
        if !payloads.isEmpty {
            let cipher = cipher
            let onEvent = onEvent
            eventQueue.async {
                for payload in payloads {
                    if case let .plaintext(plaintext) = cipher.open(payload),
                       let event = decodeMoonlightEvent(plaintext)
                    {
                        onEvent(event)
                    }
                }
            }
        }
    }

    private func handleTick(_ loop: inout EnetLoopState) {
        guard loop.state == .connected else { return }
        for datagram in loop.enet.tick() {
            transport.send(datagram)
        }
        let time = now()
        if time - loop.lastPingMs >= Self.pingIntervalMs, loop.enet.state == .connected {
            loop.lastPingMs = time
            if let sealed = seal(MoonlightInput.periodicPing()),
               let datagram = loop.enet.sendReliable(sealed)
            {
                transport.send(datagram)
            }
        }
        if loop.enet.state == .disconnected {
            enter(.closed, loop: &loop)
            let onClosed = onClosed
            eventQueue.async {
                onClosed()
            }
        }
    }

    private func checkHandshakeProgress(_ loop: inout EnetLoopState) {
        guard loop.handshake != nil else { return }
        if loop.enet.state == .connected {
            settleHandshake(connected: true, loop: &loop)
            return
        }
        let time = now()
        if loop.enet.state == .disconnected || time >= loop.handshakeDeadlineMs {
            settleHandshake(connected: false, loop: &loop)
            return
        }
        if time >= loop.nextHandshakePollMs {
            loop.nextHandshakePollMs = time + Self.handshakePollMs
            for datagram in loop.enet.tick() {
                transport.send(datagram)
            }
        }
    }

    private func settleHandshake(connected: Bool, loop: inout EnetLoopState) {
        let continuation = loop.handshake
        loop.handshake = nil
        enter(connected ? .connected : .closed, loop: &loop)
        if connected {
            loop.lastPingMs = now()
        }
        continuation?.resume(returning: connected)
    }

    private func enter(_ next: State, loop: inout EnetLoopState) {
        loop.state = next
        stateWord.store(next.rawValue, ordering: .releasing)
        sending.store(next == .connected, ordering: .releasing)
    }

    private func publishStats(from enet: EnetClient) {
        let stats = enet.stats
        acksSentWord.store(stats.acksSent, ordering: .relaxed)
        retransmitsWord.store(stats.retransmits, ordering: .relaxed)
        unknownCommandsWord.store(stats.unknownCommands, ordering: .relaxed)
        if let reason = enet.disconnectReason {
            let current = disconnectReasonBox.withValue { $0?.reason }
            if current != reason {
                disconnectReasonBox.store(DisconnectReasonBox(reason))
            }
        }
    }

    private func sleepUntilWoken(pollMs: Int32) {
        loopSleeping.store(true, ordering: .sequentiallyConsistent)
        if commandRing.hasPending || loopStopped.load(ordering: .acquiring) {
            loopSleeping.store(false, ordering: .sequentiallyConsistent)
            return
        }
        if wakeReadFd >= 0 {
            var pfd = pollfd(fd: wakeReadFd, events: Int16(POLLIN), revents: 0)
            blockingRegion("moonlight.enetWait")
            _ = Darwin.poll(&pfd, 1, pollMs)
            drainWakePipe()
        }
        loopSleeping.store(false, ordering: .sequentiallyConsistent)
    }

    private func drainRemainingOnExit(_ loop: inout EnetLoopState) {
        publishStats(from: loop.enet)
        let pending = loop.handshake
        loop.handshake = nil
        pending?.resume(returning: false)
        while let leftover = commandRing.dequeue() {
            switch leftover.payload {
            case let .connect(continuation):
                continuation.resume(returning: false)
            case let .flush(group):
                group.leave()
            case .sendOne, .sendPair, .datagram, .tick, .stop:
                break
            }
        }
    }
}
