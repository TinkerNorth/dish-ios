// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CryptoKit
import Darwin
import DishCore
import Foundation

/// Callbacks fired asynchronously by `ScreenMediaClient` (invoked off-main;
/// callers hop to `@MainActor` if touching UI state).
package struct ScreenMediaCallbacks: Sendable {
    package var onStreamEnded: @Sendable (ScreenEndReason) -> Void
    package var onStatsUpdated: @Sendable () -> Void
    package var onPollScreenState: @Sendable () -> Void
    package var onDecoderFatalError: @Sendable () -> Void
    package var onAudioSystemStop: @Sendable () -> Void

    package init(
        onStreamEnded: @escaping @Sendable (ScreenEndReason) -> Void = { _ in },
        onStatsUpdated: @escaping @Sendable () -> Void = {},
        onPollScreenState: @escaping @Sendable () -> Void = {},
        onDecoderFatalError: @escaping @Sendable () -> Void = {},
        onAudioSystemStop: @escaping @Sendable () -> Void = {}
    ) {
        self.onStreamEnded = onStreamEnded
        self.onStatsUpdated = onStatsUpdated
        self.onPollScreenState = onPollScreenState
        self.onDecoderFatalError = onDecoderFatalError
        self.onAudioSystemStop = onAudioSystemStop
    }
}

/// Optional test hook intercepting reassembled video frames instead of creating
/// a real VideoToolbox session.
package typealias VideoFrameSink = @Sendable (AssembledFrame) -> DecodedVideoEvent?

/// Protocol 6 UDP 9880 media-lane client owning:
/// - one raw POSIX UDP socket (`IP_TOS = 0x88`, `SO_RCVBUF` 4/2 MiB, `SO_NOSIGPIPE`)
///   bound to an ephemeral local port (`localPort`)
/// - one ephemeral 16-byte `viewerSalt` minted once per viewer (`viewerTag` verified
///   before opening any stream, opening each `stream.id` at most once, and reusing
///   the same socket & salt across replacement streams after `END restarted`)
/// - one dedicated `ThreadRole.mediaReceive` thread running lock-free packet
///   crypto, FEC reassembly, `REPORT`/`PING`/`PROBE_ACK` replies, VideoToolbox
///   decode dispatch, and 5 ms Opus audio decoding into `AudioRingBuffer`.
package final class ScreenMediaClient: Sendable {

    static let maxDatagramBytes = 2048
    static let af41Tos: Int32 = 0x88
    static let preferredRecvBufBytes: Int32 = 4 * 1024 * 1024
    static let fallbackRecvBufBytes: Int32 = 2 * 1024 * 1024

    package let viewerSalt: Data
    package let expectedViewerTag: String
    package let localPort: UInt16
    package let frameMailbox: PictureFrameMailbox
    package let cursorMailbox: CursorStateMailbox
    package let telemetrySeqlock = ScreenTelemetrySeqlock()
    package let audioPlayer: ScreenAudioPlayer

    package let viewportMailbox = ViewportTransformMailbox()

    /// Lock-free bundle handed directly to `PictureSurfaceView` so its RT render
    /// thread reads frames & cursor updates without `@MainActor` polling.
    package var frameSource: PictureFrameSource {
        PictureFrameSource(frames: frameMailbox, cursor: cursorMailbox, viewport: viewportMailbox)
    }

    /// Lock-free format description mailbox notifying tvOS `TVDisplayModeController`
    /// whenever VideoToolbox parses a new SPS/VPS/AV1 sequence header (zero locks).
    package let formatDescriptionMailbox = FormatDescriptionMailbox()

    let pairingKey: Data
    let socketFd: Int32
    let callbacks: ScreenMediaCallbacks
    let statsMailbox = Mailbox<ScreenStreamStatsBox>()
    let mediaUpdateMailbox = Mailbox<MediaToggleUpdate>()
    let decodedRing = DecodeCompletionRing()
    let running = AtomicBool(false)
    let wakeWriteFd = AtomicWord(-1)
    let threadDrained = DispatchGroup()
    let descriptorCodecWord = AtomicWord(0)
    let descriptorDisplayModeWord = AtomicWord(0)
    let descriptorStrategyWord = AtomicWord(0)
    let descriptorSoundStrategyWord = AtomicWord(0)
    let descriptorRefreshHzWord = AtomicWord(0)
    let descriptorSoftwareEncoderWord = AtomicWord(0)
    let descriptorStreamHdrWord = AtomicWord(0)

    /// Lifecycle-only state guarded by `TrackedLock` (never touched by hot roles).
    let lifecycle = TrackedLock(LifecycleState(), "screen.lifecycle")

    struct LifecycleState: Sendable {
        var openedStreamIds: Set<UInt32> = []
        var activeStreamId: UInt32?
        var pendingStreamId: UInt32?
        var activeVideoEnabled = false
        var activeAudioEnabled = false
        var activeCodec: ScreenVideoCodec?
        var activeVideoWidth = 0
        var activeVideoHeight = 0
        var activeVideoFps = 0
        var activeStreamHdr10 = false
        var activeChroma: String?
        var activeAudioChannels = AudioRingBuffer.channels
        var opening = false
        var closed = false
    }

    package init?(pairingKey: Data, callbacks: ScreenMediaCallbacks = ScreenMediaCallbacks()) {
        guard pairingKey.count == 32 else { return nil }
        guard let (fd, port) = Self.openMediaSocket() else { return nil }
        let salt = ScreenHardwareCaps.randomViewerSalt()
        self.pairingKey = pairingKey
        viewerSalt = salt
        expectedViewerTag = MediaCrypto.viewerTagHex(viewerSalt: salt)
        socketFd = fd
        localPort = port
        self.callbacks = callbacks
        let frames = PictureFrameMailbox()
        frameMailbox = frames
        cursorMailbox = CursorStateMailbox(renderWakeMailbox: frames)
        audioPlayer = ScreenAudioPlayer(onSystemAudioStop: callbacks.onAudioSystemStop)
    }

    deinit {
        stop()
        Darwin.close(socketFd)
    }

    /// Builds the `viewer` block for `POST /api/screen` advertising this socket's
    /// bound port, ephemeral `viewerSalt`, codecs, display ceiling, link type,
    /// resolved `StreamQuickSettings`, and AEADs.
    package func makeViewerDescription(
        display: ScreenDisplayMetrics,
        link: ViewerLinkKind = .wifi,
        cursor: Bool? = true,
        maxAudioChannels: Int? = nil,
        quickSettings: StreamQuickSettings = .defaults
    ) -> ScreenViewerDescription {
        ScreenHardwareCaps.viewerDescription(
            port: localPort,
            viewerSalt: viewerSalt,
            display: display,
            link: link,
            cursor: cursor,
            maxAudioChannels: maxAudioChannels,
            quickSettings: quickSettings
        )
    }

    /// Synchronous stream open (for direct unit tests & off-main callers).
    @discardableResult
    package func openStream(
        hostIP: String,
        stream: ScreenStreamDto,
        videoEnabled: Bool,
        audioEnabled: Bool,
        enableAudioHardware: Bool = true,
        customVideoSink: VideoFrameSink? = nil
    ) -> Bool {
        guard let validated = validateStream(hostIP: hostIP, stream: stream, videoEnabled: videoEnabled),
              let needsDrain = beginOpenStream(streamId: stream.id) else { return false }
        if needsDrain {
            drainPriorStreamLoop()
        }
        guard let effectiveAudio = startAudioForOpen(
            videoEnabled: videoEnabled,
            audioEnabled: audioEnabled,
            channels: stream.audio?.channels ?? AudioRingBuffer.channels,
            enableAudioHardware: enableAudioHardware
        ) else {
            lifecycle.withLock { state in
                state.opening = false
                if state.pendingStreamId == stream.id {
                    state.pendingStreamId = nil
                }
            }
            return false
        }
        let config = makeLoopConfig(
            stream: stream,
            validated: validated,
            videoEnabled: videoEnabled,
            audioEnabled: effectiveAudio,
            enableAudioHardware: enableAudioHardware,
            customVideoSink: customVideoSink
        )
        publishDescriptorMetadata(from: stream)
        guard let (readFd, drained) = commitOpenStream(
            stream: stream,
            codec: validated.codec,
            videoEnabled: videoEnabled,
            audioEnabled: effectiveAudio
        ) else {
            audioPlayer.stop()
            return false
        }
        launchReceiveThread(config: config, wakeReadFd: readFd, drained: drained)
        return true
    }

    func beginOpenStream(streamId: UInt32, reserveImmediately: Bool = false) -> Bool? {
        lifecycle.withLock { state -> Bool? in
            guard !state.closed, !state.opening || reserveImmediately, !state.openedStreamIds.contains(streamId) else { return nil }
            state.opening = true
            state.pendingStreamId = streamId
            if reserveImmediately {
                state.openedStreamIds.insert(streamId)
            }
            let needsDrain = state.activeStreamId != nil
            if needsDrain, running.getAndSet(false) {
                signalWakeUnchecked()
            }
            return needsDrain
        }
    }

    func startAudioForOpen(
        videoEnabled: Bool,
        audioEnabled: Bool,
        channels: Int = AudioRingBuffer.channels,
        enableAudioHardware: Bool
    ) -> Bool? {
        guard audioEnabled else { return false }
        if audioPlayer.start(channels: channels, enableHardwareOutput: enableAudioHardware) {
            return true
        }
        callbacks.onAudioSystemStop()
        return videoEnabled ? false : nil
    }

    func commitOpenStream(
        stream: ScreenStreamDto,
        codec: ScreenVideoCodec?,
        videoEnabled: Bool,
        audioEnabled: Bool
    ) -> (Int32, DispatchGroup)? {
        lifecycle.withLock { state -> (Int32, DispatchGroup)? in
            state.opening = false
            if state.pendingStreamId == stream.id {
                state.pendingStreamId = nil
            }
            guard !state.closed else { return nil }
            let (readFd, writeFd) = Self.openMediaWakePipe()
            wakeWriteFd.store(Int64(writeFd))
            state.openedStreamIds.insert(stream.id)
            state.activeStreamId = stream.id
            state.activeVideoEnabled = videoEnabled
            state.activeAudioEnabled = audioEnabled
            state.activeCodec = codec
            state.activeVideoWidth = stream.video?.width ?? 0
            state.activeVideoHeight = stream.video?.height ?? 0
            state.activeVideoFps = stream.video?.fps ?? 0
            state.activeStreamHdr10 = stream.video?.isHdr10 ?? false
            state.activeChroma = stream.video?.chroma
            state.activeAudioChannels = stream.audio?.channels ?? AudioRingBuffer.channels
            running.set(true)
            threadDrained.enter()
            return (readFd, threadDrained)
        }
    }

    /// Synchronous dynamic media toggle / in-place format reconfigure on the
    /// currently active `stream.id` (`D-103` Fast Path 2/3, zero hot-thread locks).
    @discardableResult
    package func updateMedia(
        stream: ScreenStreamDto,
        videoEnabled: Bool,
        audioEnabled: Bool,
        enableAudioHardware: Bool = true
    ) -> Bool {
        guard let codec = Self.validatedCodec(for: stream, videoEnabled: videoEnabled) else {
            return false
        }
        let params = MediaUpdateParams(stream: stream, codec: codec, videoEnabled: videoEnabled, audioEnabled: audioEnabled)
        let transition = lifecycle.withLock { state -> (valid: Bool, changed: Bool, prevAudio: Bool) in
            guard !state.closed, !state.opening, state.activeStreamId == stream.id else {
                return (false, false, false)
            }
            return (true, params.differs(from: state), state.activeAudioEnabled)
        }
        guard transition.valid else { return false }
        guard transition.changed else { return true }
        guard let effectiveAudio = reconcileAudioPlayer(
            audioEnabled: audioEnabled,
            prevAudio: transition.prevAudio,
            videoEnabled: videoEnabled,
            audioChannels: params.audioChannels,
            enableAudioHardware: enableAudioHardware
        ) else { return false }

        publishDescriptorMetadata(from: stream)
        return commitMediaUpdate(params: params, stream: stream, effectiveAudio: effectiveAudio)
    }

    /// Stops the media thread, drains VideoToolbox callbacks, halts audio
    /// playback, clears any buffered video frame, and resets telemetry under
    /// `lifecycle` strictly after the receive thread has exited.
    package func stop() {
        beginStop()
        finishStop()
    }
}

extension ScreenMediaClient {

    struct MediaUpdateParams {
        let codec: ScreenVideoCodec?
        let videoEnabled: Bool
        let audioEnabled: Bool
        let width: Int
        let height: Int
        let fps: Int
        let isHdr10: Bool
        let chroma: String?
        let audioChannels: Int

        init(stream: ScreenStreamDto, codec: ScreenVideoCodec?, videoEnabled: Bool, audioEnabled: Bool) {
            self.codec = codec
            self.videoEnabled = videoEnabled
            self.audioEnabled = audioEnabled
            width = stream.video?.width ?? 0
            height = stream.video?.height ?? 0
            fps = stream.video?.fps ?? 0
            isHdr10 = stream.video?.isHdr10 ?? false
            chroma = stream.video?.chroma
            audioChannels = stream.audio?.channels ?? AudioRingBuffer.channels
        }

        func differs(from state: LifecycleState) -> Bool {
            state.activeVideoEnabled != videoEnabled
                || state.activeAudioEnabled != audioEnabled
                || state.activeCodec != codec
                || state.activeVideoWidth != width
                || state.activeVideoHeight != height
                || state.activeVideoFps != fps
                || state.activeStreamHdr10 != isHdr10
                || state.activeChroma != chroma
                || state.activeAudioChannels != audioChannels
        }
    }

    func commitMediaUpdate(params: MediaUpdateParams, stream: ScreenStreamDto, effectiveAudio: Bool) -> Bool {
        let posted = lifecycle.withLock { state -> Bool in
            guard !state.closed, state.activeStreamId == stream.id else { return false }
            state.activeVideoEnabled = params.videoEnabled
            state.activeAudioEnabled = effectiveAudio
            state.activeCodec = params.codec
            state.activeVideoWidth = params.width
            state.activeVideoHeight = params.height
            state.activeVideoFps = params.fps
            state.activeStreamHdr10 = params.isHdr10
            state.activeChroma = params.chroma
            state.activeAudioChannels = params.audioChannels
            mediaUpdateMailbox.post(MediaToggleUpdate(
                videoEnabled: params.videoEnabled,
                audioEnabled: effectiveAudio,
                audioChannels: params.audioChannels,
                codec: params.codec,
                videoWidth: params.width,
                videoHeight: params.height,
                videoFps: params.fps,
                streamHdr10: params.isHdr10,
                chroma444: params.chroma == "444",
                maxFrameBytes: Self.clampedMaxFrameBytes(stream.maxFrameBytes)
            ))
            signalWakeUnchecked()
            return true
        }
        if !posted, effectiveAudio {
            audioPlayer.stop()
        }
        return posted
    }

    func reconcileAudioPlayer(
        audioEnabled: Bool,
        prevAudio: Bool,
        videoEnabled: Bool,
        audioChannels: Int,
        enableAudioHardware: Bool
    ) -> Bool? {
        let desired = ScreenAudioPlayer.sanitizedChannels(audioChannels)
        if audioEnabled, !prevAudio {
            if !audioPlayer.start(channels: desired, enableHardwareOutput: enableAudioHardware) {
                callbacks.onAudioSystemStop()
                return videoEnabled ? false : nil
            }
        } else if audioEnabled, prevAudio, audioPlayer.activeChannels != desired {
            // ERR-WIRE-15 / APP-EDGE-09: pause producer non-blocking so `MediaReceiveRunner`
            // switches its pre-allocated 3-bank decoder BEFORE restarting `audioPlayer`.
            audioPlayer.pauseProducerNonBlocking()
        } else if !audioEnabled, prevAudio {
            audioPlayer.stop()
        }
        return audioEnabled
    }

    /// Non-blocking teardown for `@MainActor`.
    package func stopAsync() {
        beginStop()
        audioPlayer.stopAsync()
        screenMediaTeardownQueue.async {
            self.finishStop()
        }
    }

    /// Lock-free pull of the latest published stream telemetry snapshot.
    package func takeLatestStats() -> ScreenStreamStats? {
        statsMailbox.take()?.stats
    }

    func drainPriorStreamLoop() {
        blockingRegion("screen.threadJoin")
        threadDrained.wait()
        audioPlayer.stop()
        frameMailbox.clear()
        cursorMailbox.clear()
        formatDescriptionMailbox.clear()
        _ = mediaUpdateMailbox.take()
        lifecycle.withLock { state in
            telemetrySeqlock.reset()
            state.activeStreamId = nil
            state.activeVideoEnabled = false
            state.activeAudioEnabled = false
            closeWakeWriteFdLocked()
        }
    }

    private func beginStop() {
        lifecycle.withLock { state in
            state.closed = true
            state.opening = false
            state.pendingStreamId = nil
            state.activeStreamId = nil
            state.activeVideoEnabled = false
            state.activeAudioEnabled = false
            if running.getAndSet(false) {
                signalWakeUnchecked()
            }
        }
        frameMailbox.clear()
        cursorMailbox.clear()
        formatDescriptionMailbox.clear()
        _ = mediaUpdateMailbox.take()
    }

    private func finishStop() {
        blockingRegion("screen.threadJoin")
        threadDrained.wait()
        audioPlayer.stop()
        frameMailbox.clear()
        cursorMailbox.clear()
        formatDescriptionMailbox.clear()
        _ = mediaUpdateMailbox.take()
        lifecycle.withLock { _ in
            telemetrySeqlock.reset()
            closeWakeWriteFdLocked()
        }
    }

    func signalWakeUnchecked() {
        let fd = Int32(wakeWriteFd.load())
        guard fd >= 0 else { return }
        var byte: UInt8 = 1
        _ = withUnsafePointer(to: &byte) { Darwin.write(fd, $0, 1) }
    }

    private func closeWakeWriteFdLocked() {
        let writeFd = Int32(wakeWriteFd.exchange(-1))
        if writeFd >= 0 {
            Darwin.close(writeFd)
        }
    }
}
