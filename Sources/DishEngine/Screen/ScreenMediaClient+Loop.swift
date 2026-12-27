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
    var maxFrameBytes: Int

    var replay = ReplayWindow()
    var frameStore: FrameStore
    var gapNeededScratch: [UInt8] = []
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
    var lastDecodeUs: UInt64?
    var currentWidth = 0
    var currentHeight = 0
    var hasPicture = false
    var stalled = false
    var videoBlocked = false
    var fpsWindowStartUs: UInt64 = 0
    var fpsFrameCount = 0
    var measuredFps = 0
    var bitrateWindowStartUs: UInt64 = 0
    var bitrateWindowBytes: UInt64 = 0
    var measuredBitsPerSecond: UInt64 = 0
    var lossWindowStartUs: UInt64 = 0
    var lossWindowBasePacket: UInt64 = 0
    var lossWindowBaseReceived: UInt64 = 0
    var hasLossBaseline = false
    var measuredLossPercent = 0.0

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
        maxFrameBytes = config.maxFrameBytes
        frameStore = FrameStore(maxFrameBytes: config.maxFrameBytes)
        gapNeededScratch.reserveCapacity(ShardPlan.maxBlocks)

        if videoEnabled, let activeCodec = codec, config.customVideoSink == nil {
            videoDecoder = makeVideoDecoder(codec: activeCodec)
        }
        if audioEnabled {
            opusDecoder = Opus5msDecoder()
        }
    }

    func run() {
        let now = monotonicMicrosNow()
        lastActivityUs = now
        fpsWindowStartUs = now
        bitrateWindowStartUs = now
        lossWindowStartUs = now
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
        if update.videoEnabled != videoEnabled || update.codec != codec || update.videoFps != videoFps {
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
                videoDecoder = makeVideoDecoder(codec: activeCodec)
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

    private func makeVideoDecoder(codec: ScreenVideoCodec) -> VideoToolboxDecoder {
        let decodedRing = client.decodedRing
        let wakeWriteFd = client.wakeWriteFd
        let onFatal = client.callbacks.onDecoderFatalError
        return VideoToolboxDecoder(
            codec: codec,
            mailbox: client.frameMailbox,
            onDecoded: { event in
                decodedRing.push(event)
                let fd = Int32(wakeWriteFd.load())
                if fd >= 0 {
                    var byte: UInt8 = 1
                    _ = withUnsafePointer(to: &byte) { Darwin.write(fd, $0, 1) }
                }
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
        noteReceivedTraffic(wireBytes: raw.count, packetNumber: header.packetNumber, arrivalUs: arrivalUs)
        firstPacketSeen = true
        lastActivityUs = arrivalUs
        if stalled {
            stalled = false
            maybePublishStats(nowUs: arrivalUs, force: true)
        }
        return inner.withUnsafeBytes { innerRaw in
            dispatchInnerBuffer(innerRaw, wireBytes: raw.count, arrivalUs: arrivalUs)
        }
    }

    private func dispatchInnerBuffer(_ buf: UnsafeRawBufferPointer, wireBytes: Int, arrivalUs: UInt64) -> Bool {
        guard let kind = buf.first else { return false }
        switch kind {
        case MediaMessageKind.video:
            guard let header = ScreenWire.parseVideoHeader(buf) else { return false }
            let payload = UnsafeRawBufferPointer(rebasing: buf[ShardPlan.videoHeaderBytes...])
            return handleVideoHeader(header, payload: payload, arrivalUs: arrivalUs)
        case MediaMessageKind.audio:
            guard let span = ScreenWire.parseAudioSpan(buf) else { return false }
            let primary = UnsafeRawBufferPointer(rebasing: buf[span.primaryRange])
            let previous = span.previousRange.map { UnsafeRawBufferPointer(rebasing: buf[$0]) }
            handleAudioSpan(span, primary: primary, previous: previous, arrivalUs: arrivalUs)
            return false
        default:
            guard let message = ScreenWire.parseDownlink(buf) else { return false }
            return dispatchMessage(message, wireBytes: wireBytes, arrivalUs: arrivalUs)
        }
    }

    private func noteReceivedTraffic(wireBytes: Int, packetNumber: UInt64, arrivalUs: UInt64) {
        bitrateWindowBytes &+= UInt64(max(wireBytes, 0))
        if arrivalUs >= bitrateWindowStartUs + 1_000_000 {
            let elapsedUs = max(arrivalUs - bitrateWindowStartUs, 1)
            measuredBitsPerSecond = (bitrateWindowBytes &* 8_000_000) / elapsedUs
            bitrateWindowBytes = 0
            bitrateWindowStartUs = arrivalUs
        }
        if !hasLossBaseline {
            hasLossBaseline = true
            lossWindowBasePacket = packetNumber
            lossWindowBaseReceived = frameStore.receivedPackets
            lossWindowStartUs = arrivalUs
            return
        }
        if arrivalUs >= lossWindowStartUs + 2_000_000 {
            let highest = max(packetNumber, lossWindowBasePacket)
            let expected = highest >= lossWindowBasePacket ? (highest - lossWindowBasePacket) : 0
            let received = frameStore.receivedPackets >= lossWindowBaseReceived
                ? (frameStore.receivedPackets - lossWindowBaseReceived)
                : 0
            if expected > 0 {
                let lost = expected > received ? (expected - received) : 0
                measuredLossPercent = min(max((Double(lost) / Double(expected)) * 100.0, 0.0), 100.0)
            } else {
                measuredLossPercent = 0.0
            }
            lossWindowBasePacket = highest
            lossWindowBaseReceived = frameStore.receivedPackets
            lossWindowStartUs = arrivalUs
        }
    }

    private func dispatchMessage(_ message: MediaDownlinkMessage, wireBytes: Int, arrivalUs: UInt64) -> Bool {
        switch message {
        case let .probe(probe):
            sendProbeAck(probeId: probe.probeId, datagramBytes: UInt16(clamping: wireBytes), token: probe.token)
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
        case .video, .audio, .unknown:
            return false
        }
    }

    // MARK: - Message Handlers

    private func handleVideoHeader(
        _ header: ScreenWire.VideoHeader,
        payload: UnsafeRawBufferPointer,
        arrivalUs: UInt64
    ) -> Bool {
        guard videoEnabled else { return false }
        if videoBlocked {
            videoBlocked = false
            maybePublishStats(nowUs: arrivalUs, force: true)
        }
        let pathObs = pathWindow.observe(arrivalUs: arrivalUs, sendTimeUs: header.sendTimeUs, frameIntervalUs: frameIntervalUs)
        var urgentReport = pathObs.shouldReportNow

        var decoderNeedsReset = false
        var customSinkDecoded = false
        frameStore.ingestVideo(header, payload: payload, arrivalUs: arrivalUs) { frameHeader, rawBytes in
            framesSinceReport += 1
            if pathWindow.reportOnEachCompletedFrame {
                urgentReport = true
            }
            let result = submitVideoFrame(header: frameHeader, annexB: rawBytes, submitUs: arrivalUs)
            if result.urgentReport {
                urgentReport = true
            }
            if result.resetDecoder {
                decoderNeedsReset = true
            }
            if result.customSinkDecoded {
                customSinkDecoded = true
            }
        }
        if customSinkDecoded, drainDecodedEvents(nowUs: monotonicMicrosNow()) {
            urgentReport = true
        }
        if decoderNeedsReset {
            frameStore.resetDecoder()
            urgentReport = true
        }
        if framesSinceReport >= config.reportEveryFrames {
            urgentReport = true
        }
        if let gapFrame = frameStore.writeLateGap(nowUs: arrivalUs, neededBuffer: &gapNeededScratch),
           gapFrame != lastGapReportedFrame
        {
            urgentReport = true
        }
        return urgentReport
    }

    private func submitVideoFrame(
        header: AssembledFrameHeader,
        annexB: UnsafeRawBufferPointer,
        submitUs: UInt64
    ) -> (urgentReport: Bool, resetDecoder: Bool, customSinkDecoded: Bool) {
        if let sink = config.customVideoSink {
            let behindChanged = decoderLoad.frameSubmitted(at: submitUs)
            let frame = AssembledFrame(
                frame: header.frame,
                refFrame: header.refFrame,
                isKeyframe: header.isKeyframe,
                sendTimeUs: header.sendTimeUs,
                captureAgeUs: header.captureAgeUs,
                completedAtUs: header.completedAtUs,
                bytes: Data(annexB)
            )
            if let event = sink(frame) {
                client.decodedRing.push(event)
                return (behindChanged, false, true)
            }
            return (behindChanged, false, false)
        }
        guard let videoDecoder else { return (false, false, false) }
        let accepted = videoDecoder.submit(
            frame: header.frame,
            annexB: annexB,
            isKeyframe: header.isKeyframe,
            sendTimeUs: header.sendTimeUs,
            captureAgeUs: header.captureAgeUs,
            arrivalUs: header.completedAtUs,
            submitUs: submitUs
        )
        guard accepted else {
            return (true, true, false)
        }
        return (decoderLoad.frameSubmitted(at: submitUs), false, false)
    }

    private func handleAudioSpan(
        _ span: ScreenWire.AudioSpan,
        primary: UnsafeRawBufferPointer,
        previous: UnsafeRawBufferPointer?,
        arrivalUs: UInt64
    ) {
        frameStore.recordEcho(sendTimeUs: span.sendTimeUs, arrivalUs: arrivalUs)
        guard audioEnabled, let opusDecoder else { return }
        opusDecoder.ingest(seq: span.seq, primary: primary, previous: previous, into: client.audioPlayer)
    }

    private func handleIdle(_ idle: MediaIdlePacket, arrivalUs: UInt64) -> Bool {
        let blocked = idle.state == MediaFlags.idleBlocked
        if blocked != videoBlocked {
            videoBlocked = blocked
            maybePublishStats(nowUs: arrivalUs, force: true)
        }
        frameStore.ingestIdle(idle, arrivalUs: arrivalUs)
        if videoEnabled,
           let gapFrame = frameStore.writeLateGap(nowUs: arrivalUs, neededBuffer: &gapNeededScratch),
           gapFrame != lastGapReportedFrame
        {
            return true
        }
        return false
    }
}
