// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation

/// Thread-confined decode & FEC pipeline state owned by `MediaReceiveRunner`
/// on `ThreadRole.mediaReceive` (allocated once at session open; zero locks,
/// zero steady-state heap allocations; class storage gives each field an
/// independent Swift exclusivity slot).
final class MediaPipelineState {
    var frameStore: FrameStore
    var gapNeededScratch: [UInt8] = []
    var decoderLoad = DecoderLoad()
    var pathWindow = WindowedMinimum()
    var streamClock = StreamClock()
    var videoDecoder: VideoToolboxDecoder?
    var opusDecoder: Opus5msDecoder?

    init(maxFrameBytes: Int) {
        frameStore = FrameStore(maxFrameBytes: maxFrameBytes)
        gapNeededScratch.reserveCapacity(ShardPlan.maxBlocks)
    }
}

/// Thread-confined state machine owned exclusively by `ThreadRole.mediaReceive`.
///
/// Every piece of hot-path state lives inline by value on this thread so the
/// entire packet receive, crypto, FEC, decode dispatch, and report path takes
/// ZERO locks and ZERO steady-state heap allocations.
final class MediaReceiveRunner {

    static let initialPingIntervalUs: UInt64 = 50000
    static let steadyPingIntervalUs: UInt64 = 1_000_000
    static let periodicReportIntervalUs: UInt64 = 100_000
    static let stallThresholdUs: UInt64 = 1_000_000
    static let pollThresholdUs: UInt64 = 5_000_000
    static let statsPublishIntervalUs: UInt64 = 500_000

    unowned let client: ScreenMediaClient
    let config: MediaLoopConfig
    let wakeReadFd: Int32

    var wire: MediaWireState
    var telemetry: MediaTelemetryAccumulator
    let pipeline: MediaPipelineState
    private var replay = ReplayWindow()
    private var cursorAssembler = CursorShapeAssembler()

    init(client: ScreenMediaClient, config: MediaLoopConfig, wakeReadFd: Int32) {
        self.client = client
        self.config = config
        self.wakeReadFd = wakeReadFd
        wire = MediaWireState(
            videoEnabled: config.videoEnabled,
            audioEnabled: config.audioEnabled,
            audioChannels: config.audioChannels,
            codec: config.codec,
            videoFps: config.videoFps,
            streamHdr10: config.streamHdr10,
            streamChroma444: config.chroma444,
            maxFrameBytes: config.maxFrameBytes
        )
        telemetry = MediaTelemetryAccumulator(streamHdr10: config.streamHdr10)
        pipeline = MediaPipelineState(maxFrameBytes: config.maxFrameBytes)

        if wire.videoEnabled, let activeCodec = wire.codec, config.customVideoSink == nil {
            pipeline.videoDecoder = makeVideoDecoder(
                codec: activeCodec,
                streamHdr10: wire.streamHdr10,
                streamChroma444: wire.streamChroma444
            )
        }
        if wire.audioEnabled {
            pipeline.opusDecoder = Opus5msDecoder(channels: wire.audioChannels)
        }
    }

    func run() {
        let now = monotonicMicrosNow()
        wire.seedTimers(nowUs: now)
        telemetry.seedWindows(nowUs: now)
        sendPing(nowUs: now)

        withUnsafeTemporaryAllocation(byteCount: ScreenMediaClient.maxDatagramBytes, alignment: 16) { buffer in
            while client.running.get(), !wire.streamEnded {
                autoreleasepool {
                    let timeoutMs: Int32 = (wire.videoEnabled && pipeline.frameStore.hasIncompleteFrames) ? 1 : 20
                    pollOnce(timeoutMs: timeoutMs)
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
        pipeline.videoDecoder?.invalidate()
        pipeline.videoDecoder = nil
        pipeline.opusDecoder = nil
    }
}

extension MediaReceiveRunner {

    private func applyPendingMediaUpdate(nowUs: UInt64) -> Bool {
        guard let update = client.mediaUpdateMailbox.take() else { return false }
        var urgentReport = false
        let dimensionsChanged = videoDimensionsChanged(update)
        if update.videoEnabled != wire.videoEnabled || update.codec != wire.codec
            || update.videoFps != wire.videoFps || update.streamHdr10 != wire.streamHdr10
            || update.chroma444 != wire.streamChroma444 || dimensionsChanged
        {
            urgentReport = applyVideoToggle(update, nowUs: nowUs)
        }
        let targetChannels = ScreenAudioPlayer.sanitizedChannels(update.audioChannels)
        let audioNeedsReconcile = update.audioEnabled != wire.audioEnabled
            || targetChannels != wire.audioChannels
            || (update.audioEnabled && (client.audioPlayer.isProducerPaused || client.audioPlayer.activeChannels != targetChannels))
        if audioNeedsReconcile {
            applyAudioToggleUpdate(update)
        }
        return urgentReport
    }

    private func videoDimensionsChanged(_ update: MediaToggleUpdate) -> Bool {
        guard telemetry.currentWidth > 0, telemetry.currentHeight > 0 else { return false }
        let widthChanged = update.videoWidth > 0 && update.videoWidth != telemetry.currentWidth
        let heightChanged = update.videoHeight > 0 && update.videoHeight != telemetry.currentHeight
        return widthChanged || heightChanged
    }

    private func applyVideoToggle(_ update: MediaToggleUpdate, nowUs: UInt64) -> Bool {
        let wasEnabled = wire.videoEnabled
        let previousCodec = wire.codec
        let previousHdr10 = wire.streamHdr10
        let previousChroma444 = wire.streamChroma444
        wire.videoEnabled = update.videoEnabled
        wire.codec = update.codec
        wire.videoFps = update.videoFps
        wire.streamHdr10 = update.streamHdr10
        wire.streamChroma444 = update.chroma444
        telemetry.lastFrameHdr10 = update.streamHdr10
        wire.maxFrameBytes = update.maxFrameBytes
        if wire.videoEnabled {
            if !wasEnabled {
                resetVideoReceiveState()
            }
            if config.customVideoSink == nil, let activeCodec = wire.codec {
                let needsNewDecoder = !wasEnabled || previousCodec != activeCodec
                    || previousChroma444 != wire.streamChroma444 || pipeline.videoDecoder == nil
                if needsNewDecoder {
                    pipeline.videoDecoder?.invalidate()
                    pipeline.videoDecoder = makeVideoDecoder(
                        codec: activeCodec,
                        streamHdr10: wire.streamHdr10,
                        streamChroma444: wire.streamChroma444
                    )
                } else if previousHdr10 != wire.streamHdr10 {
                    pipeline.videoDecoder?.setStreamHdr10(wire.streamHdr10)
                }
            }
            if previousHdr10 != wire.streamHdr10, !wire.streamHdr10 {
                client.frameMailbox.setHdrMetadata(nil)
            }
            return true
        }
        pipeline.videoDecoder?.invalidate()
        pipeline.videoDecoder = nil
        client.frameMailbox.clear()
        resetVideoReceiveState()
        maybePublishStats(nowUs: nowUs, force: true)
        return false
    }

    private func resetVideoReceiveState() {
        pipeline.frameStore.resetVideoState(maxFrameBytes: wire.maxFrameBytes)
        pipeline.decoderLoad.reset()
        pipeline.pathWindow = WindowedMinimum()
        wire.resetVideoReporting()
        telemetry.resetVideo()
    }

    private func makeVideoDecoder(codec: ScreenVideoCodec, streamHdr10: Bool, streamChroma444: Bool) -> VideoToolboxDecoder {
        let decodedRing = client.decodedRing
        let wakeWriteFd = client.wakeWriteFd
        let formatMailbox = client.formatDescriptionMailbox
        let onFatal = client.callbacks.onDecoderFatalError
        return VideoToolboxDecoder(
            codec: codec,
            streamHdr10: streamHdr10,
            streamChroma444: streamChroma444,
            mailbox: client.frameMailbox,
            onFormatChanged: { format in
                formatMailbox.post(format)
            },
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
        while client.running.get(), !wire.streamEnded {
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
        pipeline.frameStore.recordAcceptedPacket(packetNumber: header.packetNumber, arrivalUs: arrivalUs)
        noteReceivedDatagram(bytes: raw.count, packetNumber: header.packetNumber, nowUs: arrivalUs)
        wire.firstPacketSeen = true
        wire.lastActivityUs = arrivalUs
        if telemetry.stalled {
            telemetry.stalled = false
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
            handleAudioSpanWithSwitch(span, primary: primary, previous: previous, arrivalUs: arrivalUs)
            return false
        case MediaMessageKind.cursor:
            handleCursorPacket(buf)
            return false
        default:
            guard let message = ScreenWire.parseDownlink(buf) else { return false }
            return dispatchMessage(message, wireBytes: wireBytes, arrivalUs: arrivalUs)
        }
    }

    private func dispatchMessage(_ message: MediaDownlinkMessage, wireBytes: Int, arrivalUs: UInt64) -> Bool {
        switch message {
        case let .probe(probe):
            sendProbeAck(probeId: probe.probeId, datagramBytes: UInt16(clamping: wireBytes), token: probe.token)
            return false
        case let .pong(pong):
            if let rtt = pipeline.streamClock.recordPong(pong, clientReceiveUs: arrivalUs) {
                notePongRtt(rtt)
            }
            return false
        case let .idle(idle):
            return handleIdle(idle, arrivalUs: arrivalUs)
        case let .end(end):
            wire.streamEnded = true
            client.callbacks.onStreamEnded(end.reason)
            return false
        case .video, .audio, .cursor, .unknown:
            return false
        }
    }

    // MARK: - Message Handlers

    private func handleVideoHeader(
        _ header: ScreenWire.VideoHeader,
        payload: UnsafeRawBufferPointer,
        arrivalUs: UInt64
    ) -> Bool {
        guard wire.videoEnabled else { return false }
        if telemetry.videoBlocked {
            telemetry.videoBlocked = false
            maybePublishStats(nowUs: arrivalUs, force: true)
        }
        let pathObs = pipeline.pathWindow.observe(
            arrivalUs: arrivalUs,
            sendTimeUs: header.sendTimeUs,
            frameIntervalUs: wire.frameIntervalUs
        )
        var urgentReport = pathObs.shouldReportNow

        var decoderNeedsReset = false
        var customSinkDecoded = false
        pipeline.frameStore.ingestVideo(header, payload: payload, arrivalUs: arrivalUs) { frameHeader, rawBytes in
            wire.framesSinceReport += 1
            if pipeline.pathWindow.reportOnEachCompletedFrame {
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
            pipeline.frameStore.resetDecoder()
            urgentReport = true
        }
        if wire.framesSinceReport >= config.reportEveryFrames {
            urgentReport = true
        }
        if let gapFrame = pipeline.frameStore.writeLateGap(nowUs: arrivalUs, neededBuffer: &pipeline.gapNeededScratch),
           gapFrame != wire.lastGapReportedFrame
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
        noteHostFrameTimings(
            captureUs: header.captureUs,
            encodeUs: header.encodeUs,
            captureAgeUs: header.captureAgeUs,
            isHdr10: header.isHdr10
        )
        if let sink = config.customVideoSink {
            let behindChanged = pipeline.decoderLoad.frameSubmitted(at: submitUs)
            if let event = sink(AssembledFrame(header: header, bytes: Data(annexB))) {
                client.decodedRing.push(event)
                return (behindChanged, false, true)
            }
            return (behindChanged, false, false)
        }
        guard let videoDecoder = pipeline.videoDecoder else { return (false, false, false) }
        guard videoDecoder.submit(header: header, annexB: annexB, submitUs: submitUs) else {
            telemetry.framesDropped &+= 1
            return (true, true, false)
        }
        return (pipeline.decoderLoad.frameSubmitted(at: submitUs), false, false)
    }

    private func handleCursorPacket(_ buf: UnsafeRawBufferPointer) {
        guard buf.count >= MediaFlags.cursorHeaderBytes else { return }
        let flags = buf[1]
        let hasShape = (flags & MediaFlags.cursorHasShape) != 0
        if !hasShape {
            let hasStandard = (flags & MediaFlags.cursorStandardShape) != 0
            let standardId: UInt8? = (hasStandard && buf.count >= MediaFlags.cursorStandardShapeBytes) ? buf[12] : nil
            client.cursorMailbox.updatePosition(
                visible: (flags & MediaFlags.cursorVisible) != 0,
                x: Int16(bitPattern: (UInt16(buf[4]) << 8) | UInt16(buf[5])),
                y: Int16(bitPattern: (UInt16(buf[6]) << 8) | UInt16(buf[7])),
                hotspotX: (UInt16(buf[8]) << 8) | UInt16(buf[9]),
                hotspotY: (UInt16(buf[10]) << 8) | UInt16(buf[11]),
                shapeGen: (UInt16(buf[2]) << 8) | UInt16(buf[3]),
                standardShapeId: standardId
            )
            return
        }
        if let packet = ScreenWire.parseCursor(buf) {
            cursorAssembler.ingest(packet, into: client.cursorMailbox)
        }
    }

    private func handleIdle(_ idle: MediaIdlePacket, arrivalUs: UInt64) -> Bool {
        let blocked = idle.state == MediaFlags.idleBlocked
        if blocked != telemetry.videoBlocked {
            telemetry.videoBlocked = blocked
            maybePublishStats(nowUs: arrivalUs, force: true)
        }
        pipeline.frameStore.ingestIdle(idle, arrivalUs: arrivalUs)
        if wire.videoEnabled,
           let gapFrame = pipeline.frameStore.writeLateGap(nowUs: arrivalUs, neededBuffer: &pipeline.gapNeededScratch),
           gapFrame != wire.lastGapReportedFrame
        {
            return true
        }
        return false
    }
}
