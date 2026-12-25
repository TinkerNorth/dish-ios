// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation

/// Dedicated lock-free `ThreadRole.mediaReceive` event loop for `ScreenMediaClient`.
///
/// Every piece of hot-path state (`ReplayWindow`, `FrameStore`, `DecoderLoad`,
/// `WindowedMinimum`, `StreamClock`, `VideoToolboxDecoder`, `Opus5msDecoder`,
/// uplink `packetNumber`) lives exclusively on this thread so the entire packet
/// receive, crypto, FEC, decode dispatch, and report path takes ZERO locks.
extension ScreenMediaClient {

    func startReceiveThread(config: MediaLoopConfig) {
        let (readFd, writeFd) = Self.openMediaWakePipe()
        wakeWriteFd.store(Int64(writeFd))
        running.set(true)
        threadDrained.enter()

        let thread = Thread { [weak self] in
            ThreadRole.mediaReceive.enterThread()
            defer {
                self?.running.set(false)
                if readFd >= 0 {
                    Darwin.close(readFd)
                }
                self?.threadDrained.leave()
            }
            guard let self else { return }
            let runner = MediaReceiveRunner(client: self, config: config, wakeReadFd: readFd)
            runner.run()
        }
        thread.name = "dish.screen.media"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private static func openMediaWakePipe() -> (Int32, Int32) {
        var fds: [Int32] = [-1, -1]
        guard Darwin.pipe(&fds) == 0 else { return (-1, -1) }
        for fd in fds {
            let flags = fcntl(fd, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        }
        // Prevent SIGPIPE if a concurrent caller pokes the wake pipe as the
        // receive thread exits after END.
        _ = fcntl(fds[1], F_SETNOSIGPIPE, 1)
        return (fds[0], fds[1])
    }
}

/// Thread-confined state machine owned exclusively by `ThreadRole.mediaReceive`.
final class MediaReceiveRunner {

    static let initialPingIntervalUs: UInt64 = 50000
    static let steadyPingIntervalUs: UInt64 = 1_000_000
    static let periodicReportIntervalUs: UInt64 = 100_000
    static let stallThresholdUs: UInt64 = 1_000_000
    static let pollThresholdUs: UInt64 = 5_000_000
    static let statsPublishIntervalUs: UInt64 = 500_000
    static let defaultFrameIntervalUs: UInt64 = 16667

    unowned let client: ScreenMediaClient
    let config: MediaLoopConfig
    let wakeReadFd: Int32

    var replay = ReplayWindow()
    var frameStore = FrameStore()
    var decoderLoad = DecoderLoad()
    var pathWindow = WindowedMinimum()
    var streamClock = StreamClock()
    var videoDecoder: VideoToolboxDecoder?
    var opusDecoder: Opus5msDecoder?
    var hasAudioSeq = false
    var lastAudioSeq: UInt32 = 0

    var nextUpPacketNumber: UInt64 = 1
    var nextPingSeq: UInt32 = 1
    var framesSinceReport = 0
    var lastGapReportedFrame: UInt32 = 0

    var firstPacketSeen = false
    var lastActivityUs: UInt64 = 0
    var lastPingUs: UInt64 = 0
    var lastReportUs: UInt64 = 0
    var lastPollTriggeredUs: UInt64 = 0
    var lastStatsPublishUs: UInt64 = 0
    var streamEnded = false

    var lastPipelineUs: UInt16 = 0
    var lastCaptureToDisplayUs: UInt64?
    var currentWidth = 0
    var currentHeight = 0
    var hasPicture = false
    var stalled = false
    var videoBlocked = false
    var fpsWindowStartUs: UInt64 = 0
    var fpsFrameCount = 0
    var measuredFps = 0

    init(client: ScreenMediaClient, config: MediaLoopConfig, wakeReadFd: Int32) {
        self.client = client
        self.config = config
        self.wakeReadFd = wakeReadFd

        if config.videoEnabled, config.customVideoSink == nil {
            let decodedRing = client.decodedRing
            let onFatal = client.callbacks.onDecoderFatalError
            videoDecoder = VideoToolboxDecoder(
                codec: config.codec,
                mailbox: client.frameMailbox,
                onDecoded: { [weak client] event in
                    decodedRing.push(event)
                    client?.signalWake()
                },
                onFatalError: onFatal
            )
        }
        if config.audioEnabled {
            opusDecoder = Opus5msDecoder()
        }
    }

    func run() {
        let now = monotonicMicrosNow()
        lastActivityUs = now
        fpsWindowStartUs = now
        lastStatsPublishUs = now
        sendPing(nowUs: now)

        withUnsafeTemporaryAllocation(byteCount: ScreenMediaClient.maxDatagramBytes, alignment: 16) { buffer in
            while client.running.get(), !streamEnded {
                pollOnce(timeoutMs: 20)
                drainWakePipe()
                let tickNow = monotonicMicrosNow()
                var needImmediateReport = drainDecodedEvents(nowUs: tickNow)
                if drainSocket(into: buffer) {
                    needImmediateReport = true
                }
                let postNow = monotonicMicrosNow()
                if checkTimers(nowUs: postNow, forceReport: needImmediateReport) {
                    sendReport(nowUs: postNow)
                }
                maybePublishStats(nowUs: postNow, force: false)
            }
        }
        videoDecoder?.invalidate()
    }

    // MARK: - Poll & Socket Drain

    private func pollOnce(timeoutMs: Int32) {
        var fds = [
            pollfd(fd: client.socketFd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeReadFd, events: Int16(POLLIN), revents: 0)
        ]
        let count: nfds_t = wakeReadFd >= 0 ? 2 : 1
        blockingRegion("screen.poll")
        _ = Darwin.poll(&fds, count, timeoutMs)
    }

    private func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        var scratch = [UInt8](repeating: 0, count: 64)
        while scratch.withUnsafeMutableBytes({ Darwin.read(wakeReadFd, $0.baseAddress, 64) }) > 0 {}
    }

    private func drainSocket(into buffer: UnsafeMutableRawBufferPointer) -> Bool {
        var wantReport = false
        guard let base = buffer.baseAddress else { return false }
        while client.running.get(), !streamEnded {
            let received = Darwin.recvfrom(client.socketFd, base, buffer.count, MSG_DONTWAIT, nil, nil)
            if received <= 0 {
                break
            }
            let arrivalUs = monotonicMicrosNow()
            let slice = UnsafeRawBufferPointer(start: base, count: received)
            if handleDatagram(slice, arrivalUs: arrivalUs) {
                wantReport = true
            }
        }
        return wantReport
    }

    private func handleDatagram(_ raw: UnsafeRawBufferPointer, arrivalUs: UInt64) -> Bool {
        guard let header = MediaCrypto.parseHeader(raw), header.streamId == config.streamId, replay.fresh(header.packetNumber),
              let inner = try? MediaCrypto.open(
                  aead: config.aead,
                  key: config.downKey,
                  datagram: raw,
                  header: header
              ) else { return false }

        replay.accept(header.packetNumber)
        frameStore.recordAcceptedPacket(packetNumber: header.packetNumber, arrivalUs: arrivalUs)
        firstPacketSeen = true
        lastActivityUs = arrivalUs
        if stalled {
            stalled = false
            maybePublishStats(nowUs: arrivalUs, force: true)
        }
        guard let message = ScreenWire.parseDownlink(inner) else { return false }
        return dispatchMessage(message, wireBytes: raw.count, arrivalUs: arrivalUs)
    }

    private func dispatchMessage(_ message: MediaDownlinkMessage, wireBytes: Int, arrivalUs: UInt64) -> Bool {
        switch message {
        case let .video(packet):
            return handleVideo(packet, arrivalUs: arrivalUs)
        case let .audio(packet):
            handleAudio(packet, arrivalUs: arrivalUs)
            return false
        case let .probe(probe):
            sendInner(ScreenWire.encodeProbeAck(
                probeId: probe.probeId,
                datagramBytes: UInt16(clamping: wireBytes),
                token: probe.token
            ))
            return false
        case let .pong(pong):
            streamClock.recordPong(pong, clientReceiveUs: arrivalUs)
            return false
        case let .idle(idle):
            return handleIdle(idle, arrivalUs: arrivalUs)
        case let .end(end):
            streamEnded = true
            client.callbacks.onStreamEnded(end.reason)
            return false
        case .unknown:
            return false
        }
    }

    // MARK: - Message Handlers

    private func handleVideo(_ packet: MediaVideoPacket, arrivalUs: UInt64) -> Bool {
        guard config.videoEnabled else { return false }
        if videoBlocked {
            videoBlocked = false
            maybePublishStats(nowUs: arrivalUs, force: true)
        }
        let intervalUs = measuredFps > 0 ? UInt64(1_000_000 / max(measuredFps, 1)) : Self.defaultFrameIntervalUs
        let pathObs = pathWindow.observe(arrivalUs: arrivalUs, sendTimeUs: packet.sendTimeUs, frameIntervalUs: intervalUs)
        var urgentReport = pathObs.shouldReportNow

        let emitted = frameStore.ingestVideo(packet, arrivalUs: arrivalUs)
        for complete in emitted {
            framesSinceReport += 1
            if pathWindow.reportOnEachCompletedFrame {
                urgentReport = true
            }
            if submitVideoFrame(complete, submitUs: arrivalUs) {
                urgentReport = true
            }
        }
        if framesSinceReport >= config.reportEveryFrames {
            urgentReport = true
        }
        if let gap = frameStore.lateGap(nowUs: arrivalUs), gap.frame != lastGapReportedFrame {
            urgentReport = true
        }
        return urgentReport
    }

    private func submitVideoFrame(_ frame: AssembledFrame, submitUs: UInt64) -> Bool {
        if let sink = config.customVideoSink {
            let behindChanged = decoderLoad.frameSubmitted(at: submitUs)
            if let event = sink(frame) {
                client.decodedRing.push(event)
                return drainDecodedEvents(nowUs: monotonicMicrosNow()) || behindChanged
            }
            return behindChanged
        }
        guard let videoDecoder else { return false }
        let accepted = videoDecoder.submit(
            frame: frame.frame,
            annexB: frame.bytes,
            isKeyframe: frame.isKeyframe,
            sendTimeUs: frame.sendTimeUs,
            captureAgeUs: frame.captureAgeUs,
            arrivalUs: frame.completedAtUs,
            submitUs: submitUs
        )
        guard accepted else {
            if !frame.isKeyframe {
                frameStore.resetDecoder()
                return true
            }
            return false
        }
        return decoderLoad.frameSubmitted(at: submitUs)
    }

    private func handleAudio(_ packet: MediaAudioPacket, arrivalUs: UInt64) {
        guard config.audioEnabled, let opusDecoder else { return }
        if !config.videoEnabled {
            frameStore.recordEcho(sendTimeUs: packet.sendTimeUs, arrivalUs: arrivalUs)
        }
        if hasAudioSeq {
            let delta = packet.seq &- lastAudioSeq
            if delta == 0 || delta >= 0x8000_0000 {
                return
            }
            if delta == 2, let previous = packet.previous {
                opusDecoder.decode(previous, into: client.audioPlayer.ring)
            } else if delta > 2 {
                opusDecoder.reset()
            }
        }
        hasAudioSeq = true
        lastAudioSeq = packet.seq
        opusDecoder.decode(packet.primary, into: client.audioPlayer.ring)
    }

    private func handleIdle(_ idle: MediaIdlePacket, arrivalUs: UInt64) -> Bool {
        let blocked = idle.state == MediaFlags.idleBlocked
        if blocked != videoBlocked {
            videoBlocked = blocked
            maybePublishStats(nowUs: arrivalUs, force: true)
        }
        frameStore.ingestIdle(idle, arrivalUs: arrivalUs)
        if let gap = frameStore.lateGap(nowUs: arrivalUs), gap.frame != lastGapReportedFrame {
            return true
        }
        return false
    }
}
