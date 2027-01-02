// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CDishSimd
import CryptoKit
import Darwin
import DishCore
import Foundation

/// Serial off-main queue draining media receive threads, `AVAudioSession` /
/// RemoteIO startup, and teardown so `@MainActor` never blocks on joins or IPC.
let screenMediaTeardownQueue = DispatchQueue(label: "com.tinkernorth.dish.screen.teardown", qos: .userInitiated)
/// Async non-blocking open/toggle handoffs, stream validation, UDP socket
/// setup, and thread launch for `ScreenMediaClient`.
extension ScreenMediaClient {

    struct ValidatedStream {
        let aead: MediaAead
        let streamSalt: Data
        let destination: sockaddr_in
        let codec: ScreenVideoCodec?
    }

    /// Non-blocking stream open for `@MainActor`: validates and reserves
    /// `stream.id` immediately, publishes descriptor metadata lock-free, and
    /// offloads any prior-stream drain + `AVAudioSession`/RemoteIO startup onto
    /// serial `screenMediaTeardownQueue`.
    @discardableResult
    package func openStreamAsync(
        hostIP: String,
        stream: ScreenStreamDto,
        videoEnabled: Bool,
        audioEnabled: Bool,
        enableAudioHardware: Bool = true,
        customVideoSink: VideoFrameSink? = nil
    ) -> Bool {
        guard let validated = validateStream(hostIP: hostIP, stream: stream, videoEnabled: videoEnabled),
              let needsDrain = beginOpenStream(streamId: stream.id, reserveImmediately: true) else { return false }
        publishDescriptorMetadata(from: stream)
        let config = makeLoopConfig(
            stream: stream,
            validated: validated,
            videoEnabled: videoEnabled,
            audioEnabled: audioEnabled,
            enableAudioHardware: enableAudioHardware,
            customVideoSink: customVideoSink
        )
        screenMediaTeardownQueue.async {
            self.completeAsyncOpen(
                stream: stream,
                config: config,
                needsDrain: needsDrain,
                videoEnabled: videoEnabled,
                audioEnabled: audioEnabled,
                enableAudioHardware: enableAudioHardware
            )
        }
        return true
    }

    /// Non-blocking dynamic media toggle for `@MainActor`.
    @discardableResult
    package func updateMediaAsync(
        stream: ScreenStreamDto,
        videoEnabled: Bool,
        audioEnabled: Bool,
        enableAudioHardware: Bool = true
    ) -> Bool {
        guard Self.validatedCodec(for: stream, videoEnabled: videoEnabled) != nil else { return false }
        let eligible = lifecycle.withLock { state in
            !state.closed && (state.activeStreamId == stream.id || state.pendingStreamId == stream.id)
        }
        guard eligible else { return false }
        publishDescriptorMetadata(from: stream)
        screenMediaTeardownQueue.async {
            _ = self.updateMedia(
                stream: stream,
                videoEnabled: videoEnabled,
                audioEnabled: audioEnabled,
                enableAudioHardware: enableAudioHardware
            )
        }
        return true
    }

    private func completeAsyncOpen(
        stream: ScreenStreamDto,
        config: MediaLoopConfig,
        needsDrain: Bool,
        videoEnabled: Bool,
        audioEnabled: Bool,
        enableAudioHardware: Bool
    ) {
        if needsDrain {
            drainPriorStreamLoop()
        }
        guard isPendingOpenValid(streamId: stream.id) else { return }
        guard let effectiveAudio = startAudioForOpen(
            videoEnabled: videoEnabled,
            audioEnabled: audioEnabled,
            channels: stream.audio?.channels ?? AudioRingBuffer.channels,
            enableAudioHardware: enableAudioHardware
        ) else {
            clearPendingOpen(streamId: stream.id)
            return
        }
        let effectiveConfig = config.withAudioEnabled(effectiveAudio)
        guard let (readFd, drained) = commitOpenStream(
            stream: stream,
            codec: effectiveConfig.codec,
            videoEnabled: videoEnabled,
            audioEnabled: effectiveAudio
        ) else {
            audioPlayer.stop()
            return
        }
        launchReceiveThread(config: effectiveConfig, wakeReadFd: readFd, drained: drained)
    }

    private func isPendingOpenValid(streamId: UInt32) -> Bool {
        lifecycle.withLock { state in
            if !state.closed, state.pendingStreamId == streamId {
                return true
            }
            if state.pendingStreamId == streamId {
                state.pendingStreamId = nil
                state.opening = false
            }
            return false
        }
    }

    private func clearPendingOpen(streamId: UInt32) {
        lifecycle.withLock { state in
            state.opening = false
            if state.pendingStreamId == streamId {
                state.pendingStreamId = nil
            }
        }
    }

    func launchReceiveThread(config: MediaLoopConfig, wakeReadFd: Int32, drained: DispatchGroup) {
        let thread = Thread { [weak self] in
            ThreadRole.mediaReceive.enterThread()
            _ = dish_set_thread_realtime(16667, 2000, 4000)
            defer {
                self?.running.store(false, ordering: .releasing)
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
        openNonBlockingWakePipe()
    }

    func validateStream(hostIP: String, stream: ScreenStreamDto, videoEnabled: Bool) -> ValidatedStream? {
        guard stream.viewerTag.lowercased() == expectedViewerTag,
              stream.port >= 1,
              stream.port <= Int(UInt16.max),
              let aead = MediaAead(rawValue: stream.aead),
              let streamSalt = hexDecode(stream.salt),
              streamSalt.count == MediaCrypto.saltBytes,
              let destination = Self.makeSockaddr(ip: hostIP, port: UInt16(stream.port)),
              let codec = Self.validatedCodec(for: stream, videoEnabled: videoEnabled) else
        {
            return nil
        }
        return ValidatedStream(aead: aead, streamSalt: streamSalt, destination: destination, codec: codec)
    }

    static func validatedCodec(for stream: ScreenStreamDto, videoEnabled: Bool) -> ScreenVideoCodec?? {
        if let video = stream.video {
            guard let parsed = ScreenVideoCodec(rawValue: video.codec) else { return nil }
            return .some(parsed)
        }
        return videoEnabled ? nil : .some(nil)
    }

    static func clampedMaxFrameBytes(_ limit: Int) -> Int {
        guard limit > 0 else { return ShardPlan.maxFrameBytes }
        return min(limit, ShardPlan.maxFrameBytes)
    }

    func makeLoopConfig(
        stream: ScreenStreamDto,
        validated: ValidatedStream,
        videoEnabled: Bool,
        audioEnabled: Bool,
        enableAudioHardware: Bool = true,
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
            captureStrategy: stream.captureStrategy ?? stream.telemetry?.strategyActive ?? stream.video?.displayMode,
            videoFps: stream.video?.fps ?? 0,
            streamHdr10: stream.video?.isHdr10 ?? false,
            chroma444: stream.video?.isChroma444 ?? false,
            maxFrameBytes: Self.clampedMaxFrameBytes(stream.maxFrameBytes),
            videoEnabled: videoEnabled,
            audioEnabled: audioEnabled,
            enableAudioHardware: enableAudioHardware,
            audioChannels: stream.audio?.channels ?? AudioRingBuffer.channels,
            reportEveryFrames: max(stream.reportEveryFrames, 1),
            customVideoSink: customVideoSink
        )
    }

    static func openMediaSocket() -> (Int32, UInt16)? {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tos = af41Tos
        _ = setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, socklen_t(MemoryLayout<Int32>.size))
        var serviceType = Int32(NET_SERVICE_TYPE_VI)
        _ = setsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &serviceType, socklen_t(MemoryLayout<Int32>.size))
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
