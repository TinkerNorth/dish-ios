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

    func launchReceiveThread(config: MediaLoopConfig, wakeReadFd: Int32, drained: DispatchGroup) {
        let thread = Thread { [weak self] in
            ThreadRole.mediaReceive.enterThread()
            defer {
                self?.running.set(false)
                if wakeReadFd >= 0 {
                    Darwin.close(wakeReadFd)
                }
                drained.leave()
            }
            guard let self else { return }
            let runner = MediaReceiveRunner(client: self, config: config, wakeReadFd: wakeReadFd)
            runner.run()
        }
        thread.name = "dish.screen.media"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    static func openMediaWakePipe() -> (Int32, Int32) {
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

    var videoEnabled: Bool
    var audioEnabled: Bool
    var codec: ScreenVideoCodec?
    var videoFps: Int
    var streamHdr10: Bool
    var maxFrameBytes: Int

    var replay = ReplayWindow()
    var frameStore: FrameStore
    var decoderLoad = DecoderLoad()
    var pathWindow = WindowedMinimum()
    var streamClock = StreamClock()
    var videoDecoder: VideoToolboxDecoder?
    var opusDecoder: Opus5msDecoder?

    var nextUpPacketNumber: UInt64 = 0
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
    var lastCaptureUs = 0
    var lastEncodeUs = 0
    var lastHostQueueUs = 0
    var lastClientDecodeUs = 0
    var lastJitterUs = 0
    var prevRttUs: UInt64?
    var framesDropped = 0
    var lastFrameHdr10 = false
    var rateWindowStartUs: UInt64 = 0
    var rateWindowBytes: UInt64 = 0
    var rateWindowReceivedStart: UInt64 = 0
    var rateWindowHighestStart: UInt64 = 0
    var rateWindowHasBaseline = false
    var measuredBitrateBps = 0
    var measuredLossPerMillion: Int?
    var currentWidth = 0
    var currentHeight = 0
    var hasPicture = false
    var stalled = false
    var videoBlocked = false
    var fpsWindowStartUs: UInt64 = 0
    var fpsFrameCount = 0
    var measuredFps = 0

    var frameIntervalUs: UInt64 {
        videoFps > 0 ? UInt64(1_000_000 / max(videoFps, 1)) : Self.defaultFrameIntervalUs
    }

    init(client: ScreenMediaClient, config: MediaLoopConfig, wakeReadFd: Int32) {
        self.client = client
        self.config = config
        self.wakeReadFd = wakeReadFd
        videoEnabled = config.videoEnabled
        audioEnabled = config.audioEnabled
        codec = config.codec
        videoFps = config.videoFps
        streamHdr10 = config.streamHdr10
        lastFrameHdr10 = config.streamHdr10
        maxFrameBytes = config.maxFrameBytes
        frameStore = FrameStore(maxFrameBytes: config.maxFrameBytes)

        if videoEnabled, let activeCodec = codec, config.customVideoSink == nil {
            videoDecoder = makeVideoDecoder(codec: activeCodec, streamHdr10: streamHdr10)
        }
        if audioEnabled {
            opusDecoder = Opus5msDecoder()
        }
    }

    func run() {
        let now = monotonicMicrosNow()
        lastActivityUs = now
        fpsWindowStartUs = now
        rateWindowStartUs = now
        lastStatsPublishUs = now
        sendPing(nowUs: now)

        withUnsafeTemporaryAllocation(byteCount: ScreenMediaClient.maxDatagramBytes, alignment: 16) { buffer in
            while client.running.get(), !streamEnded {
                autoreleasepool {
                    pollOnce(timeoutMs: 20)
                    drainWakePipe()
                    let tickNow = monotonicMicrosNow()
                    var needImmediateReport = applyPendingMediaUpdate(nowUs: tickNow)
                    if drainDecodedEvents(nowUs: tickNow) {
                        needImmediateReport = true
                    }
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
        }
        // Drain all async VideoToolbox callbacks BEFORE `drained.leave()` runs.
        videoDecoder?.invalidate()
        videoDecoder = nil
        opusDecoder = nil
    }

    // MARK: - Dynamic Media Toggle
}

extension MediaReceiveRunner {

    private func applyPendingMediaUpdate(nowUs: UInt64) -> Bool {
        guard let update = client.mediaUpdateMailbox.take() else { return false }
        var urgentReport = false
        if update.videoEnabled != videoEnabled || update.codec != codec
            || update.videoFps != videoFps || update.streamHdr10 != streamHdr10
        {
            urgentReport = applyVideoToggle(update, nowUs: nowUs)
        }
        if update.audioEnabled != audioEnabled {
            audioEnabled = update.audioEnabled
            if audioEnabled {
                if let existing = opusDecoder {
                    existing.resetStream()
                } else {
                    opusDecoder = Opus5msDecoder()
                }
            } else {
                opusDecoder = nil
            }
        }
        return urgentReport
    }

    private func applyVideoToggle(_ update: MediaToggleUpdate, nowUs: UInt64) -> Bool {
        let wasEnabled = videoEnabled
        videoEnabled = update.videoEnabled
        codec = update.codec
        videoFps = update.videoFps
        streamHdr10 = update.streamHdr10
        lastFrameHdr10 = update.streamHdr10
        maxFrameBytes = update.maxFrameBytes
        if videoEnabled {
            if !wasEnabled {
                frameStore.resetVideoState(maxFrameBytes: maxFrameBytes)
                decoderLoad.reset()
                pathWindow = WindowedMinimum()
                framesSinceReport = 0
                lastGapReportedFrame = 0
                hasPicture = false
                currentWidth = 0
                currentHeight = 0
                videoBlocked = false
            }
            if config.customVideoSink == nil, let activeCodec = codec {
                videoDecoder?.invalidate()
                videoDecoder = makeVideoDecoder(codec: activeCodec, streamHdr10: streamHdr10)
            }
            return true
        }
        videoDecoder?.invalidate()
        videoDecoder = nil
        client.frameMailbox.clear()
        frameStore.resetVideoState(maxFrameBytes: maxFrameBytes)
        decoderLoad.reset()
        pathWindow = WindowedMinimum()
        framesSinceReport = 0
        lastGapReportedFrame = 0
        hasPicture = false
        currentWidth = 0
        currentHeight = 0
        videoBlocked = false
        maybePublishStats(nowUs: nowUs, force: true)
        return false
    }

    private func makeVideoDecoder(codec: ScreenVideoCodec, streamHdr10: Bool) -> VideoToolboxDecoder {
        let decodedRing = client.decodedRing
        let onFatal = client.callbacks.onDecoderFatalError
        let clientRef = client
        return VideoToolboxDecoder(
            codec: codec,
            streamHdr10: streamHdr10,
            mailbox: client.frameMailbox,
            onDecoded: { [weak clientRef] event in
                decodedRing.push(event)
                clientRef?.signalWakeFromDecodeCallback()
            },
            onFatalError: onFatal
        )
    }

    // MARK: - Poll & Socket Drain

    private func pollOnce(timeoutMs: Int32) {
        var fds = (
            pollfd(fd: client.socketFd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeReadFd, events: Int16(POLLIN), revents: 0)
        )
        let count: nfds_t = wakeReadFd >= 0 ? 2 : 1
        blockingRegion("screen.poll")
        withUnsafeMutablePointer(to: &fds) { ptr in
            ptr.withMemoryRebound(to: pollfd.self, capacity: 2) { pollPtr in
                _ = Darwin.poll(pollPtr, count, timeoutMs)
            }
        }
    }

    private func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        withUnsafeTemporaryAllocation(byteCount: 64, alignment: 1) { scratch in
            guard let base = scratch.baseAddress else { return }
            while Darwin.read(wakeReadFd, base, 64) > 0 {}
        }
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
        noteReceivedDatagram(bytes: raw.count, packetNumber: header.packetNumber, nowUs: arrivalUs)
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
            sendProbeAck(probeId: probe.probeId, datagramBytes: UInt16(clamping: wireBytes), token: probe.token)
            return false
        case let .pong(pong):
            if let rtt = streamClock.recordPong(pong, clientReceiveUs: arrivalUs) {
                notePongRtt(rtt)
            }
            return false
        case let .idle(idle):
            return handleIdle(idle, arrivalUs: arrivalUs)
        case let .end(end):
            streamEnded = true
            client.callbacks.onStreamEnded(end.reason)
            return false
        case .cursor:
            return false
        case .unknown:
            return false
        }
    }

    // MARK: - Message Handlers

    private func handleVideo(_ packet: MediaVideoPacket, arrivalUs: UInt64) -> Bool {
        guard videoEnabled else { return false }
        if videoBlocked {
            videoBlocked = false
            maybePublishStats(nowUs: arrivalUs, force: true)
        }
        let pathObs = pathWindow.observe(arrivalUs: arrivalUs, sendTimeUs: packet.sendTimeUs, frameIntervalUs: frameIntervalUs)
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
        noteHostFrameTimings(
            captureUs: frame.captureUs,
            encodeUs: frame.encodeUs,
            captureAgeUs: frame.captureAgeUs,
            isHdr10: frame.isHdr10
        )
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
            isHdr10: frame.isHdr10,
            captureUs: frame.captureUs,
            encodeUs: frame.encodeUs,
            sendTimeUs: frame.sendTimeUs,
            captureAgeUs: frame.captureAgeUs,
            arrivalUs: frame.completedAtUs,
            submitUs: submitUs
        )
        guard accepted else {
            framesDropped &+= 1
            frameStore.resetDecoder()
            return true
        }
        return decoderLoad.frameSubmitted(at: submitUs)
    }

    private func handleAudio(_ packet: MediaAudioPacket, arrivalUs: UInt64) {
        frameStore.recordEcho(sendTimeUs: packet.sendTimeUs, arrivalUs: arrivalUs)
        guard audioEnabled, let opusDecoder else { return }
        opusDecoder.ingest(packet, into: client.audioPlayer)
    }

    private func handleIdle(_ idle: MediaIdlePacket, arrivalUs: UInt64) -> Bool {
        let blocked = idle.state == MediaFlags.idleBlocked
        if blocked != videoBlocked {
            videoBlocked = blocked
            maybePublishStats(nowUs: arrivalUs, force: true)
        }
        frameStore.ingestIdle(idle, arrivalUs: arrivalUs)
        if videoEnabled, let gap = frameStore.lateGap(nowUs: arrivalUs), gap.frame != lastGapReportedFrame {
            return true
        }
        return false
    }
}
