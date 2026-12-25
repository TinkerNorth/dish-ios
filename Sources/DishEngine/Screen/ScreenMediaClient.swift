// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation
import Synchronization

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
///   before opening a stream, and opening at most once per viewer)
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
    let decodedRing = DecodeCompletionRing()
    let running = AtomicBool(false)
    let wakeWriteFd = AtomicWord(-1)
    let threadDrained = DispatchGroup()

    /// Lifecycle-only state guarded by `Mutex` (never touched by `mediaReceive`).
    private let lifecycle = Mutex(LifecycleState())

    private struct LifecycleState {
        var streamOpened = false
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

    /// Opens the media lane for `stream` after verifying `viewerTag` matches and
    /// enforcing the contract's "open at most once per viewer" rule.
    @discardableResult
    package func openStream(
        hostIP: String,
        stream: ScreenStreamDto,
        videoEnabled: Bool,
        audioEnabled: Bool,
        enableAudioHardware: Bool = true,
        customVideoSink: VideoFrameSink? = nil
    ) -> Bool {
        guard stream.viewerTag.lowercased() == expectedViewerTag,
              let aead = MediaAead(rawValue: stream.aead),
              let streamSalt = hexToBytes(stream.salt),
              streamSalt.count == MediaCrypto.saltBytes,
              let destination = Self.makeSockaddr(ip: hostIP, port: UInt16(clamping: stream.port)) else
        {
            return false
        }
        let canOpen = lifecycle.withLock { state -> Bool in
            guard !state.closed, !state.streamOpened else { return false }
            state.streamOpened = true
            return true
        }
        guard canOpen else { return false }

        let upKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey, streamSalt: streamSalt, viewerSalt: viewerSalt, streamId: stream.id, direction: .up
        )
        let downKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey, streamSalt: streamSalt, viewerSalt: viewerSalt, streamId: stream.id, direction: .down
        )
        let codec = ScreenVideoCodec(rawValue: stream.video?.codec ?? "") ?? .h264
        let config = MediaLoopConfig(
            streamId: stream.id,
            aead: aead,
            upKey: upKey,
            downKey: downKey,
            destination: destination,
            codec: codec,
            videoEnabled: videoEnabled,
            audioEnabled: audioEnabled,
            reportEveryFrames: max(stream.reportEveryFrames, 1),
            customVideoSink: customVideoSink
        )
        if audioEnabled {
            _ = audioPlayer.start(enableHardwareOutput: enableAudioHardware)
        }
        startReceiveThread(config: config)
        return true
    }

    /// Stops the media thread, closes the wake pipe, halts audio playback, and
    /// clears any buffered video frame. Safe to call repeatedly.
    package func stop() {
        lifecycle.withLock { $0.closed = true }
        if running.getAndSet(false) {
            signalWake()
        }
        threadDrained.wait()
        audioPlayer.stop()
        frameMailbox.clear()
        let writeFd = Int32(wakeWriteFd.exchange(-1))
        if writeFd >= 0 {
            Darwin.close(writeFd)
        }
    }

    /// Lock-free pull of the latest published stream telemetry snapshot.
    package func takeLatestStats() -> ScreenStreamStats? {
        statsMailbox.take()?.stats
    }

    /// Non-blocking 1-byte wake into the media receive thread's `poll` loop.
    func signalWake() {
        let fd = Int32(wakeWriteFd.load())
        guard fd >= 0 else { return }
        var byte: UInt8 = 1
        _ = withUnsafePointer(to: &byte) { Darwin.write(fd, $0, 1) }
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

/// Immutable configuration handed once to the `mediaReceive` thread.
struct MediaLoopConfig: Sendable {
    let streamId: UInt32
    let aead: MediaAead
    let upKey: SymmetricKey
    let downKey: SymmetricKey
    let destination: sockaddr_in
    let codec: ScreenVideoCodec
    let videoEnabled: Bool
    let audioEnabled: Bool
    let reportEveryFrames: Int
    let customVideoSink: VideoFrameSink?
}
