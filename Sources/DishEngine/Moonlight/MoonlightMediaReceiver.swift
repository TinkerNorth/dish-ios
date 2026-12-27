// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CDishSimd
import CoreMedia
import CoreVideo
import Darwin
import DishCore
import Foundation
import Synchronization

/// Configuration for a live clean-room Moonlight RTP video + audio stream.
package struct MoonlightMediaConfig: Sendable {
    package let hostIp: String
    package let videoPort: UInt16
    package let audioPort: UInt16
    package let videoPingPayload: String?
    package let audioPingPayload: String?
    package let videoCodec: ScreenVideoCodec
    package let audioChannels: Int
    package let hdr10: Bool
    package let chroma444: Bool
    package let videoEncryptionKey: Data?
    package let audioEncryptionKey: Data?
    package let rikeyId: Int32
    package let enableAudioHardware: Bool

    package init(
        hostIp: String,
        videoPort: UInt16,
        audioPort: UInt16,
        videoPingPayload: String? = nil,
        audioPingPayload: String? = nil,
        videoCodec: ScreenVideoCodec = .hevc,
        audioChannels: Int = 2,
        hdr10: Bool = false,
        chroma444: Bool = false,
        videoEncryptionKey: Data? = nil,
        audioEncryptionKey: Data? = nil,
        rikeyId: Int32 = 0,
        enableAudioHardware: Bool = true
    ) {
        self.hostIp = hostIp
        self.videoPort = videoPort
        self.audioPort = audioPort
        self.videoPingPayload = videoPingPayload
        self.audioPingPayload = audioPingPayload
        self.videoCodec = videoCodec
        self.audioChannels = audioChannels
        self.hdr10 = hdr10
        self.chroma444 = chroma444
        self.videoEncryptionKey = videoEncryptionKey
        self.audioEncryptionKey = audioEncryptionKey
        self.rikeyId = rikeyId
        self.enableAudioHardware = enableAudioHardware
    }
}

/// Clean-room lock-free Moonlight RTP video (`47998`) + audio (`48000`) media
/// receiver feeding directly into `VideoToolboxDecoder` -> `PictureFrameMailbox`
/// and `Opus5msDecoder` -> `ScreenAudioPlayer` (zero locks, zero steady-state
/// heap allocations, `SO_NET_SERVICE_TYPE = NET_SERVICE_TYPE_VI`).
package final class MoonlightMediaReceiver: Sendable {
    private static let pingIntervalNs: UInt64 = 500_000_000
    private static let maxDatagramBytes = 2048
    private static let recvBufBytes: Int32 = 2 * 1024 * 1024
    private static let af41Tos: Int32 = 0x88

    package let frameMailbox = PictureFrameMailbox()
    package let cursorMailbox = CursorStateMailbox()
    package let formatDescriptionMailbox = FormatDescriptionMailbox()
    package let telemetrySeqlock = ScreenTelemetrySeqlock()

    package var frameSource: PictureFrameSource {
        PictureFrameSource(frames: frameMailbox, cursor: cursorMailbox)
    }

    private let running = AtomicBool(false)
    private let hdr10Enabled = AtomicBool(false)
    private let fatalDecodeFlag = AtomicBool(false)
    private let completionRing = DecodeCompletionRing()
    private let idrRequestedCallback = Mailbox<MoonlightIdrCallbackBox>()
    private let videoFdWord = Atomic<Int32>(-1)
    private let audioFdWord = Atomic<Int32>(-1)
    private let drained = DispatchGroup()

    package init() {}

    deinit {
        stop()
    }

    package func setOnIdrRequested(_ callback: @escaping @Sendable () -> Void) {
        idrRequestedCallback.post(MoonlightIdrCallbackBox(callback))
    }

    package func setStreamHdr10(_ enabled: Bool) {
        hdr10Enabled.set(enabled)
    }

    @discardableResult
    package func start(config: MoonlightMediaConfig) -> Bool {
        guard !running.getAndSet(true) else { return false }
        hdr10Enabled.set(config.hdr10)
        fatalDecodeFlag.set(false)
        guard let videoAddr = Self.makeSockaddr(ip: config.hostIp, port: config.videoPort),
              let audioAddr = Self.makeSockaddr(ip: config.hostIp, port: config.audioPort),
              let videoFd = Self.openMediaUdpSocket(),
              let audioFd = Self.openMediaUdpSocket() else
        {
            running.set(false)
            return false
        }
        videoFdWord.store(videoFd, ordering: .releasing)
        audioFdWord.store(audioFd, ordering: .releasing)
        drained.enter()
        let thread = Thread { [weak self] in
            ThreadRole.mediaReceive.enterThread()
            dish_set_thread_realtime(16667, 2000, 4000)
            defer { self?.drained.leave() }
            self?.runLoop(config: config, videoFd: videoFd, audioFd: audioFd, videoAddr: videoAddr, audioAddr: audioAddr)
        }
        thread.name = "dish.moonlight.media"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    package func stop() {
        let wasRunning = running.getAndSet(false)
        let vfd = videoFdWord.exchange(-1, ordering: .acquiringAndReleasing)
        let afd = audioFdWord.exchange(-1, ordering: .acquiringAndReleasing)
        if vfd >= 0 {
            Darwin.close(vfd)
        }
        if afd >= 0 {
            Darwin.close(afd)
        }
        if wasRunning {
            _ = drained.wait(timeout: .now() + 1.5)
        }
        frameMailbox.clear()
        cursorMailbox.clear()
        formatDescriptionMailbox.clear()
    }

    private func runLoop(
        config: MoonlightMediaConfig,
        videoFd: Int32,
        audioFd: Int32,
        videoAddr: sockaddr_in,
        audioAddr: sockaddr_in
    ) {
        let decoder = makeVideoDecoder(config: config)
        let channels = max(config.audioChannels, 2)
        let audioPlayer = config.enableAudioHardware ? ScreenAudioPlayer(channels: channels, driftResamplingEnabled: true) : nil
        audioPlayer?.start()
        defer {
            audioPlayer?.stop()
            decoder.invalidate()
        }

        let context = MoonlightLoopContext(
            config: config,
            videoFd: videoFd,
            audioFd: audioFd,
            videoAddr: videoAddr,
            audioAddr: audioAddr,
            videoReassembler: MoonlightVideoReassembler(encryptionKey: config.videoEncryptionKey),
            audioReassembler: MoonlightAudioReassembler(encryptionKey: config.audioEncryptionKey, rikeyId: config.rikeyId),
            decoder: decoder,
            opusDecoder: Opus5msDecoder(channels: channels),
            audioPlayer: audioPlayer,
            videoPingFallback: config.videoPingPayload.map { MoonlightMediaPing.ssPing(payload: $0, sequence: 1) },
            audioPingFallback: config.audioPingPayload.map { MoonlightMediaPing.ssPing(payload: $0, sequence: 1) }
        )
        var state = MoonlightLoopMetrics(
            lastWindowNs: DispatchTime.now().uptimeNanoseconds,
            recvBuf: [UInt8](repeating: 0, count: Self.maxDatagramBytes)
        )
        while running.get() {
            autoreleasepool {
                stepMediaLoop(context: context, state: &state)
            }
        }
    }

    private func makeVideoDecoder(config: MoonlightMediaConfig) -> VideoToolboxDecoder {
        VideoToolboxDecoder(
            codec: config.videoCodec,
            streamHdr10: config.hdr10,
            streamChroma444: config.chroma444,
            mailbox: frameMailbox,
            onFormatChanged: { [formatDescriptionMailbox] desc in
                formatDescriptionMailbox.post(desc)
            },
            onDecoded: { [completionRing] event in
                completionRing.push(event)
            },
            onFatalError: { [fatalDecodeFlag] in
                fatalDecodeFlag.set(true)
            }
        )
    }

    private func stepMediaLoop(context: MoonlightLoopContext, state: inout MoonlightLoopMetrics) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        sendPingsIfDue(nowNs: nowNs, context: context, state: &state)
        if let fresh = idrRequestedCallback.take() {
            state.idrCallbackHeld = fresh
        }
        if fatalDecodeFlag.getAndSet(false) {
            context.decoder.reset()
            state.idrCallbackHeld?.callback()
        }
        drainDecodedEvents(&state)
        pollMediaSockets(context: context, state: &state)
        publishWindowIfDue(nowNs: nowNs, metrics: &state)
    }

    private func sendPingsIfDue(nowNs: UInt64, context: MoonlightLoopContext, state: inout MoonlightLoopMetrics) {
        guard nowNs &- state.lastPingNs >= Self.pingIntervalNs else { return }
        state.lastPingNs = nowNs
        sendPing(
            fd: context.videoFd,
            addr: context.videoAddr,
            payload: context.config.videoPingPayload,
            fallback: context.videoPingFallback,
            seq: state.pingSeq
        )
        sendPing(
            fd: context.audioFd,
            addr: context.audioAddr,
            payload: context.config.audioPingPayload,
            fallback: context.audioPingFallback,
            seq: state.pingSeq
        )
        state.pingSeq &+= 1
    }

    private func pollMediaSockets(context: MoonlightLoopContext, state: inout MoonlightLoopMetrics) {
        var pfds: [pollfd] = [
            pollfd(fd: context.videoFd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: context.audioFd, events: Int16(POLLIN), revents: 0)
        ]
        guard Darwin.poll(&pfds, 2, 1) > 0 else { return }
        if (pfds[0].revents & Int16(POLLIN)) != 0 {
            let idrCallback = state.idrCallbackHeld
            drainVideoSocket(
                fd: context.videoFd,
                reassembler: context.videoReassembler,
                decoder: context.decoder,
                chroma444: context.config.chroma444,
                metrics: &state,
                idrCallback: idrCallback
            )
        }
        if (pfds[1].revents & Int16(POLLIN)) != 0 {
            drainAudioSocket(
                fd: context.audioFd,
                reassembler: context.audioReassembler,
                opusDecoder: context.opusDecoder,
                audioPlayer: context.audioPlayer,
                metrics: &state
            )
        }
    }

    private func drainDecodedEvents(_ metrics: inout MoonlightLoopMetrics) {
        completionRing.drain { event in
            metrics.framesDecoded &+= 1
            metrics.fpsFrames += 1
            if event.width > 0, event.height > 0 {
                metrics.width = event.width
                metrics.height = event.height
            }
            metrics.lastDecodeUs = UInt32(clamping: event.decodeUs)
        }
    }

    private func drainVideoSocket(
        fd: Int32,
        reassembler: MoonlightVideoReassembler,
        decoder: VideoToolboxDecoder,
        chroma444: Bool,
        metrics: inout MoonlightLoopMetrics,
        idrCallback: MoonlightIdrCallbackBox?
    ) {
        for _ in 0 ..< 64 {
            let received: Int = metrics.recvBuf.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(fd, base, raw.count, MSG_DONTWAIT)
            }
            guard received > 0 else { break }
            metrics.bytesInWindow &+= UInt64(received)
            let arrivalUs = DispatchTime.now().uptimeNanoseconds / 1000
            metrics.recvBuf.withUnsafeBytes { raw in
                let slice = UnsafeRawBufferPointer(rebasing: raw[..<received])
                reassembler.ingest(slice) { meta, accessUnit in
                    let isHdr = hdr10Enabled.get()
                    let rawUnit = UnsafeRawBufferPointer(accessUnit)
                    let ok = decoder.submit(
                        frame: meta.frameIndex,
                        annexB: rawUnit,
                        isKeyframe: meta.isKeyframe,
                        isHdr10: isHdr,
                        isChroma444: chroma444,
                        arrivalUs: arrivalUs,
                        submitUs: DispatchTime.now().uptimeNanoseconds / 1000
                    )
                    if !ok, meta.isKeyframe {
                        idrCallback?.callback()
                    }
                }
            }
        }
    }

    private func drainAudioSocket(
        fd: Int32,
        reassembler: MoonlightAudioReassembler,
        opusDecoder: Opus5msDecoder?,
        audioPlayer: ScreenAudioPlayer?,
        metrics: inout MoonlightLoopMetrics
    ) {
        for _ in 0 ..< 32 {
            let received: Int = metrics.recvBuf.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(fd, base, raw.count, MSG_DONTWAIT)
            }
            guard received > 0 else { break }
            metrics.bytesInWindow &+= UInt64(received)
            metrics.recvBuf.withUnsafeBytes { raw in
                let slice = UnsafeRawBufferPointer(rebasing: raw[..<received])
                reassembler.ingest(slice) { _, opusSlice, _ in
                    guard let opusDecoder, let audioPlayer else { return }
                    _ = opusDecoder.decodeRaw(UnsafeRawBufferPointer(opusSlice), into: audioPlayer)
                }
            }
        }
    }

    private func publishWindowIfDue(nowNs: UInt64, metrics: inout MoonlightLoopMetrics) {
        guard nowNs &- metrics.lastWindowNs >= 1_000_000_000 else { return }
        let elapsedSec = Double(nowNs &- metrics.lastWindowNs) / 1_000_000_000.0
        let bps = Int(min(Double(metrics.bytesInWindow) * 8.0 / max(elapsedSec, 0.1), Double(Int.max)))
        let fps = Int(min(Double(metrics.fpsFrames) / max(elapsedSec, 0.1), Double(Int.max)))
        telemetrySeqlock.write(ScreenTelemetryHotValues(
            clientDecodeUs: Int(metrics.lastDecodeUs),
            fps: fps,
            bitrateBps: bps,
            hdr10Active: hdr10Enabled.get()
        ))
        metrics.lastWindowNs = nowNs
        metrics.fpsFrames = 0
        metrics.bytesInWindow = 0
    }
}

extension MoonlightMediaReceiver {
    private func sendPing(fd: Int32, addr: sockaddr_in, payload: String?, fallback: Data?, seq: UInt32) {
        let packet = payload.map { MoonlightMediaPing.ssPing(payload: $0, sequence: seq) } ?? fallback ?? MoonlightMediaPing.legacy
        var dst = addr
        _ = packet.withUnsafeBytes { raw in
            withUnsafePointer(to: &dst) { addrPtr in
                addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.sendto(fd, raw.baseAddress, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private static func openMediaUdpSocket() -> Int32? {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tos = af41Tos
        _ = setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, socklen_t(MemoryLayout<Int32>.size))
        var serviceType = Int32(NET_SERVICE_TYPE_VI)
        _ = setsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &serviceType, socklen_t(MemoryLayout<Int32>.size))
        var rcvBuf = recvBufBytes
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size))
        _ = Darwin.fcntl(fd, F_SETFL, O_NONBLOCK)
        return fd
    }

    private static func makeSockaddr(ip: String, port: UInt16) -> sockaddr_in? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let ok = ip.withCString { Darwin.inet_pton(AF_INET, $0, &addr.sin_addr) }
        return ok == 1 ? addr : nil
    }
}

private struct MoonlightLoopContext {
    let config: MoonlightMediaConfig
    let videoFd: Int32
    let audioFd: Int32
    let videoAddr: sockaddr_in
    let audioAddr: sockaddr_in
    let videoReassembler: MoonlightVideoReassembler
    let audioReassembler: MoonlightAudioReassembler
    let decoder: VideoToolboxDecoder
    let opusDecoder: Opus5msDecoder?
    let audioPlayer: ScreenAudioPlayer?
    let videoPingFallback: Data?
    let audioPingFallback: Data?
}

private struct MoonlightLoopMetrics {
    var lastWindowNs: UInt64
    var lastPingNs: UInt64 = 0
    var pingSeq: UInt32 = 1
    var recvBuf: [UInt8]
    var idrCallbackHeld: MoonlightIdrCallbackBox?
    var framesDecoded: UInt64 = 0
    var fpsFrames = 0
    var bytesInWindow: UInt64 = 0
    var width = 0
    var height = 0
    var lastDecodeUs: UInt32 = 0
}

private final class MoonlightIdrCallbackBox: Sendable {
    let callback: @Sendable () -> Void

    init(_ callback: @escaping @Sendable () -> Void) {
        self.callback = callback
    }
}
