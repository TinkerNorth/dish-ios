// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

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

/// Lock-free dynamic toggle payload delivered via `Mailbox` to `mediaReceive`
/// when `videoHere` or `audioHere` changes on the same `stream.id`.
final class MediaToggleUpdate: Sendable {
    let videoEnabled: Bool
    let audioEnabled: Bool
    let codec: ScreenVideoCodec?
    let videoFps: Int
    let maxFrameBytes: Int

    init(
        videoEnabled: Bool,
        audioEnabled: Bool,
        codec: ScreenVideoCodec?,
        videoFps: Int,
        maxFrameBytes: Int
    ) {
        self.videoEnabled = videoEnabled
        self.audioEnabled = audioEnabled
        self.codec = codec
        self.videoFps = videoFps
        self.maxFrameBytes = maxFrameBytes
    }
}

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
    package let frameMailbox = PictureFrameMailbox()
    package let audioPlayer: ScreenAudioPlayer

    let pairingKey: Data
    let socketFd: Int32
    let callbacks: ScreenMediaCallbacks
    let statsMailbox = Mailbox<ScreenStreamStatsBox>()
    let mediaUpdateMailbox = Mailbox<MediaToggleUpdate>()
    let decodedRing = DecodeCompletionRing()
    let running = AtomicBool(false)
    let wakeWriteFd = AtomicWord(-1)
    let threadDrained = DispatchGroup()

    /// Lifecycle-only state guarded by `TrackedLock` (never touched by hot roles).
    private let lifecycle = TrackedLock(LifecycleState(), "screen.lifecycle")

    private struct LifecycleState: Sendable {
        var openedStreamIds: Set<UInt32> = []
        var activeStreamId: UInt32?
        var activeVideoEnabled = false
        var activeAudioEnabled = false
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
        audioPlayer = ScreenAudioPlayer(onSystemAudioStop: callbacks.onAudioSystemStop)
    }

    deinit {
        stop()
        Darwin.close(socketFd)
    }

    /// Builds the `viewer` block for `POST /api/screen` advertising this socket's
    /// bound port, ephemeral `viewerSalt`, codecs, display ceiling, and AEADs.
    package func makeViewerDescription(display: ScreenDisplayMetrics) -> ScreenViewerDescription {
        ScreenHardwareCaps.viewerDescription(port: localPort, viewerSalt: viewerSalt, display: display)
    }

    /// Opens the media lane for `stream` after verifying `viewerTag`, port range,
    /// AEAD, codec, and enforcing "open each `stream.id` at most once".
    /// If an earlier stream was active on this viewer (e.g. `END restarted`),
    /// cleanly drains the previous receive thread before opening the replacement
    /// stream on the same UDP socket and `viewerSalt`.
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
            enableAudioHardware: enableAudioHardware
        ) else {
            lifecycle.withLock { $0.opening = false }
            return false
        }
        let config = makeLoopConfig(
            stream: stream,
            validated: validated,
            videoEnabled: videoEnabled,
            audioEnabled: effectiveAudio,
            customVideoSink: customVideoSink
        )
        guard let (readFd, drained) = commitOpenStream(
            streamId: stream.id,
            videoEnabled: videoEnabled,
            audioEnabled: effectiveAudio
        ) else {
            audioPlayer.stop()
            return false
        }
        launchReceiveThread(config: config, wakeReadFd: readFd, drained: drained)
        return true
    }

    private func beginOpenStream(streamId: UInt32) -> Bool? {
        lifecycle.withLock { state -> Bool? in
            guard !state.closed, !state.opening, !state.openedStreamIds.contains(streamId) else { return nil }
            state.opening = true
            let needsDrain = state.activeStreamId != nil
            if needsDrain, running.getAndSet(false) {
                signalWakeUnchecked()
            }
            return needsDrain
        }
    }

    private func startAudioForOpen(
        videoEnabled: Bool,
        audioEnabled: Bool,
        enableAudioHardware: Bool
    ) -> Bool? {
        guard audioEnabled else { return false }
        if audioPlayer.start(enableHardwareOutput: enableAudioHardware) {
            return true
        }
        callbacks.onAudioSystemStop()
        return videoEnabled ? false : nil
    }

    private func commitOpenStream(
        streamId: UInt32,
        videoEnabled: Bool,
        audioEnabled: Bool
    ) -> (Int32, DispatchGroup)? {
        lifecycle.withLock { state -> (Int32, DispatchGroup)? in
            state.opening = false
            guard !state.closed else { return nil }
            let (readFd, writeFd) = Self.openMediaWakePipe()
            wakeWriteFd.store(Int64(writeFd))
            state.openedStreamIds.insert(streamId)
            state.activeStreamId = streamId
            state.activeVideoEnabled = videoEnabled
            state.activeAudioEnabled = audioEnabled
            running.set(true)
            threadDrained.enter()
            return (readFd, threadDrained)
        }
    }

    /// Dynamically toggles `videoEnabled` and/or `audioEnabled` on the currently
    /// active `stream.id` without tearing down the stream or resetting packet
    /// numbers. Returns `false` if the stream is no longer active or the video
    /// codec is unsupported.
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
        let transition = lifecycle.withLock { state -> (valid: Bool, changed: Bool, prevAudio: Bool) in
            guard !state.closed, !state.opening, state.activeStreamId == stream.id else {
                return (false, false, false)
            }
            let changed = (state.activeVideoEnabled != videoEnabled) || (state.activeAudioEnabled != audioEnabled)
            return (true, changed, state.activeAudioEnabled)
        }
        guard transition.valid else { return false }
        guard transition.changed else { return true }

        var effectiveAudio = audioEnabled
        if audioEnabled, !transition.prevAudio {
            if !audioPlayer.start(enableHardwareOutput: enableAudioHardware) {
                callbacks.onAudioSystemStop()
                if !videoEnabled {
                    return false
                }
                effectiveAudio = false
            }
        } else if !audioEnabled, transition.prevAudio {
            audioPlayer.stop()
        }

        let posted = lifecycle.withLock { state -> Bool in
            guard !state.closed, state.activeStreamId == stream.id else { return false }
            state.activeVideoEnabled = videoEnabled
            state.activeAudioEnabled = effectiveAudio
            mediaUpdateMailbox.post(MediaToggleUpdate(
                videoEnabled: videoEnabled,
                audioEnabled: effectiveAudio,
                codec: codec,
                videoFps: stream.video?.fps ?? 0,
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

    /// Stops the media thread, drains VideoToolbox callbacks, halts audio
    /// playback, clears any buffered video frame, and closes the wake pipe only
    /// after every producer of `signalWake` has exited. Safe to call repeatedly.
    package func stop() {
        lifecycle.withLock { state in
            state.closed = true
            state.activeStreamId = nil
            state.activeVideoEnabled = false
            state.activeAudioEnabled = false
            if running.getAndSet(false) {
                signalWakeUnchecked()
            }
        }
        threadDrained.wait()
        audioPlayer.stop()
        frameMailbox.clear()
        _ = mediaUpdateMailbox.take()
        lifecycle.withLock { _ in
            closeWakeWriteFdLocked()
        }
    }

    /// Lock-free pull of the latest published stream telemetry snapshot.
    package func takeLatestStats() -> ScreenStreamStats? {
        statsMailbox.take()?.stats
    }

    /// Lock-free 1-byte wake called ONLY from VideoToolbox's async decode
    /// callback (which is strictly drained via `VTDecompressionSessionWaitForAsynchronousFrames`
    /// before `threadDrained.leave()`, so `wakeWriteFd` cannot be closed while running).
    func signalWakeFromDecodeCallback() {
        signalWakeUnchecked()
    }

    private func signalWakeUnchecked() {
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

    private func drainPriorStreamLoop() {
        threadDrained.wait()
        audioPlayer.stop()
        frameMailbox.clear()
        _ = mediaUpdateMailbox.take()
        lifecycle.withLock { state in
            state.activeStreamId = nil
            state.activeVideoEnabled = false
            state.activeAudioEnabled = false
            closeWakeWriteFdLocked()
        }
    }

    // MARK: - Validation & Config
}

extension ScreenMediaClient {

    private struct ValidatedStream {
        let aead: MediaAead
        let streamSalt: Data
        let destination: sockaddr_in
        let codec: ScreenVideoCodec?
    }

    private func validateStream(hostIP: String, stream: ScreenStreamDto, videoEnabled: Bool) -> ValidatedStream? {
        guard stream.viewerTag.lowercased() == expectedViewerTag,
              stream.port >= 1,
              stream.port <= Int(UInt16.max),
              let aead = MediaAead(rawValue: stream.aead),
              let streamSalt = hexToBytes(stream.salt),
              streamSalt.count == MediaCrypto.saltBytes,
              let destination = Self.makeSockaddr(ip: hostIP, port: UInt16(stream.port)),
              let codec = Self.validatedCodec(for: stream, videoEnabled: videoEnabled) else
        {
            return nil
        }
        return ValidatedStream(aead: aead, streamSalt: streamSalt, destination: destination, codec: codec)
    }

    /// Returns `.some(codec)` when valid (`codec == nil` only for sound-only
    /// streams with `stream.video == nil`), or `nil` when `stream.video?.codec`
    /// is missing (for video streams) or unknown.
    private static func validatedCodec(for stream: ScreenStreamDto, videoEnabled: Bool) -> ScreenVideoCodec?? {
        if let video = stream.video {
            guard let parsed = ScreenVideoCodec(rawValue: video.codec) else { return nil }
            return .some(parsed)
        }
        return videoEnabled ? nil : .some(nil)
    }

    private static func clampedMaxFrameBytes(_ limit: Int) -> Int {
        guard limit > 0 else { return ShardPlan.maxFrameBytes }
        return min(limit, ShardPlan.maxFrameBytes)
    }

    private func makeLoopConfig(
        stream: ScreenStreamDto,
        validated: ValidatedStream,
        videoEnabled: Bool,
        audioEnabled: Bool,
        customVideoSink: VideoFrameSink?
    ) -> MediaLoopConfig {
        let upKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey,
            streamSalt: validated.streamSalt,
            viewerSalt: viewerSalt,
            streamId: stream.id,
            direction: .up
        )
        let downKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey,
            streamSalt: validated.streamSalt,
            viewerSalt: viewerSalt,
            streamId: stream.id,
            direction: .down
        )
        return MediaLoopConfig(
            streamId: stream.id,
            aead: validated.aead,
            upKey: upKey,
            downKey: downKey,
            destination: validated.destination,
            codec: validated.codec,
            videoFps: stream.video?.fps ?? 0,
            maxFrameBytes: Self.clampedMaxFrameBytes(stream.maxFrameBytes),
            videoEnabled: videoEnabled,
            audioEnabled: audioEnabled,
            reportEveryFrames: max(stream.reportEveryFrames, 1),
            customVideoSink: customVideoSink
        )
    }

    // MARK: - Socket Setup

    private static func openMediaSocket() -> (Int32, UInt16)? {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var tos = af41Tos
        _ = setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, socklen_t(MemoryLayout<Int32>.size))

        var rcvBuf = preferredRecvBufBytes
        if setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size)) != 0 {
            var fallback = fallbackRecvBufBytes
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &fallback, socklen_t(MemoryLayout<Int32>.size))
        }

        var bindAddr = sockaddr_in()
        bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_port = 0
        bindAddr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bound: Int32 = withUnsafePointer(to: &bindAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return nil
        }

        var actual = sockaddr_in()
        var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named: Int32 = withUnsafeMutablePointer(to: &actual) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &actualLen)
            }
        }
        guard named == 0 else {
            Darwin.close(fd)
            return nil
        }
        let port = UInt16(bigEndian: actual.sin_port)
        guard port > 0 else {
            Darwin.close(fd)
            return nil
        }
        return (fd, port)
    }

    static func makeSockaddr(ip: String, port: UInt16) -> sockaddr_in? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let ok = ip.withCString { Darwin.inet_pton(AF_INET, $0, &addr.sin_addr) }
        return ok == 1 ? addr : nil
    }
}

/// Immutable initial configuration handed once to the `mediaReceive` thread.
struct MediaLoopConfig: Sendable {
    let streamId: UInt32
    let aead: MediaAead
    let upKey: SymmetricKey
    let downKey: SymmetricKey
    let destination: sockaddr_in
    let codec: ScreenVideoCodec?
    let videoFps: Int
    let maxFrameBytes: Int
    let videoEnabled: Bool
    let audioEnabled: Bool
    let reportEveryFrames: Int
    let customVideoSink: VideoFrameSink?
}
