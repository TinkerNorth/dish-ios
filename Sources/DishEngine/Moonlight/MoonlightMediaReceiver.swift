// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CDishSimd
import CoreMedia
import CoreVideo
import Darwin
import DishCore
import Foundation
import Synchronization

/// Serial off-main queue draining Moonlight RTP media threads so `@MainActor`
/// never blocks on thread joins during stream teardown.
private let moonlightMediaTeardownQueue = DispatchQueue(
    label: "com.tinkernorth.dish.moonlight.mediaTeardown",
    qos: .userInitiated
)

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
    package let startAudioMuted: Bool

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
        enableAudioHardware: Bool = true,
        startAudioMuted: Bool = false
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
        self.startAudioMuted = startAudioMuted
    }
}

private final class PrivacyMuteRelay: Sendable {
    let muted = Atomic<Bool>(false)
    let callback = WaitFreeBox<MoonlightIdrCallbackBox>(nil, name: "moonlight.privacyMute")
}

/// Clean-room lock-free Moonlight RTP video (`47998`) + audio (`48000`) media
/// receiver supporting both IPv4 and IPv6 sockets, feeding directly into
/// `VideoToolboxDecoder` -> `PictureFrameMailbox` and `Opus5msDecoder` ->
/// `ScreenAudioPlayer` (zero locks, zero steady-state heap allocations,
/// `SO_NET_SERVICE_TYPE = NET_SERVICE_TYPE_VI`, thread-owned socket fds, and
/// lifetime-owned wake pipe).
package final class MoonlightMediaReceiver: Sendable {
    static let recvBufBytes: Int32 = 2 * 1024 * 1024
    static let af41Tos: Int32 = 0x88
    private static let pingIntervalNs: UInt64 = 500_000_000
    private static let maxDatagramBytes = 2048

    package let frameMailbox: PictureFrameMailbox
    package let cursorMailbox: CursorStateMailbox
    package let viewportMailbox = ViewportTransformMailbox()
    package let formatDescriptionMailbox = FormatDescriptionMailbox()
    package let telemetrySeqlock = ScreenTelemetrySeqlock()

    package var frameSource: PictureFrameSource {
        PictureFrameSource(frames: frameMailbox, cursor: cursorMailbox, viewport: viewportMailbox)
    }

    let hdr10Enabled = Atomic<Bool>(false)
    private let audioPlayer: ScreenAudioPlayer
    private let running = Atomic<Bool>(false)
    private let privacyMute = PrivacyMuteRelay()
    private let fatalDecodeFlag = Atomic<Bool>(false)
    private let completionRing = DecodeCompletionRing()
    private let idrRequestedCallback = Mailbox<MoonlightIdrCallbackBox>()
    private let wakeReadFd: Int32
    private let wakeWriteFd: Int32
    private let drained = DispatchGroup()

    package init() {
        let frames = PictureFrameMailbox()
        frameMailbox = frames
        cursorMailbox = CursorStateMailbox(renderWakeMailbox: frames)
        let relay = privacyMute
        audioPlayer = ScreenAudioPlayer(channels: 2, driftResamplingEnabled: true, onSystemAudioStop: {
            relay.muted.store(true, ordering: .releasing)
            relay.callback.withValue { $0?.callback() }
        })
        let (readFd, writeFd) = openNonBlockingWakePipe()
        wakeReadFd = readFd
        wakeWriteFd = writeFd
    }

    deinit {
        stop()
        if wakeWriteFd >= 0 {
            Darwin.close(wakeWriteFd)
        }
        if wakeReadFd >= 0 {
            Darwin.close(wakeReadFd)
        }
    }

    package func setOnIdrRequested(_ callback: @escaping @Sendable () -> Void) {
        idrRequestedCallback.post(MoonlightIdrCallbackBox(callback))
    }

    package func setOnLocalAudioPrivacyMute(_ callback: @escaping @Sendable () -> Void) {
        privacyMute.callback.store(MoonlightIdrCallbackBox(callback))
    }

    package var isLocalMuted: Bool {
        audioPlayer.isLocalMuted || privacyMute.muted.load(ordering: .acquiring)
    }

    package func setLocalMuted(_ muted: Bool) {
        privacyMute.muted.store(false, ordering: .releasing)
        audioPlayer.setLocalMuted(muted)
        if !muted, !audioPlayer.isRunning, running.load(ordering: .acquiring) {
            audioPlayer.startAsync(channels: audioPlayer.activeChannels, enableHardwareOutput: true)
        }
    }

    package func audioHealthSnapshot() -> AudioHealthMetrics {
        audioPlayer.healthSnapshot()
    }

    package func setStreamHdr10(_ enabled: Bool) {
        hdr10Enabled.store(enabled, ordering: .releasing)
        if !enabled {
            frameMailbox.setHdrMetadata(nil)
        }
        signalWake()
    }

    /// Lock-free handler for Moonlight `0x010E HDR_MODE` control events (`D-103`):
    /// updates HDR10 flag and mastering luminance metadata atomically with zero
    /// locks or allocations so HDR10 <-> SDR switches cleanly mid-stream.
    package func setHdrMode(enabled: Bool, metadata: MoonlightHdrMetadata?) {
        hdr10Enabled.store(enabled, ordering: .releasing)
        if enabled, let metadata {
            frameMailbox.setHdrMetadata(HdrLuminanceMetadata(
                maxDisplayLuminance: metadata.maxDisplayLuminance,
                minDisplayLuminance: metadata.minDisplayLuminance,
                maxContentLightLevel: metadata.maxContentLightLevel,
                maxFrameAverageLightLevel: metadata.maxFrameAverageLightLevel
            ))
        } else {
            frameMailbox.setHdrMetadata(nil)
        }
        signalWake()
    }

    @discardableResult
    package func start(config: MoonlightMediaConfig) -> Bool {
        guard !running.exchange(true, ordering: .acquiringAndReleasing) else { return false }
        hdr10Enabled.store(config.hdr10, ordering: .releasing)
        fatalDecodeFlag.store(false, ordering: .releasing)
        guard let videoAddr = Self.makeAddress(ip: config.hostIp, port: config.videoPort),
              let audioAddr = Self.makeAddress(ip: config.hostIp, port: config.audioPort),
              let videoFd = Self.openMediaUdpSocket(family: videoAddr.family) else
        {
            running.store(false, ordering: .releasing)
            return false
        }
        guard let audioFd = Self.openMediaUdpSocket(family: audioAddr.family) else {
            Darwin.close(videoFd)
            running.store(false, ordering: .releasing)
            return false
        }
        let channels = max(config.audioChannels, 2)
        privacyMute.muted.store(false, ordering: .releasing)
        audioPlayer.setLocalMuted(config.startAudioMuted)
        audioPlayer.startAsync(channels: channels, enableHardwareOutput: config.enableAudioHardware)
        drainWakePipe()
        drained.enter()
        let group = drained
        let player = audioPlayer
        let thread = Thread { [weak self] in
            ThreadRole.mediaReceive.enterThread()
            dish_set_thread_realtime(16667, 2000, 4000)
            defer {
                Darwin.close(videoFd)
                Darwin.close(audioFd)
                group.leave()
            }
            self?.runLoop(
                config: config,
                videoFd: videoFd,
                audioFd: audioFd,
                videoAddr: videoAddr,
                audioAddr: audioAddr,
                audioPlayer: player
            )
        }
        thread.name = "dish.moonlight.media"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    /// Synchronous teardown (for `deinit` and off-main callers).
    package func stop() {
        let wasRunning = running.exchange(false, ordering: .acquiringAndReleasing)
        signalWake()
        if wasRunning {
            blockingRegion("moonlight.mediaJoin")
            _ = drained.wait(timeout: .now() + 1.5)
        }
        audioPlayer.stop()
        frameMailbox.clear()
        cursorMailbox.clear()
        formatDescriptionMailbox.clear()
    }

    /// Non-blocking teardown for `@MainActor` callers: signals the wake pipe
    /// immediately and joins the media thread on serial `moonlightMediaTeardownQueue`.
    package func stopAsync() {
        let wasRunning = running.exchange(false, ordering: .acquiringAndReleasing)
        signalWake()
        audioPlayer.stopAsync()
        frameMailbox.clear()
        cursorMailbox.clear()
        formatDescriptionMailbox.clear()
        guard wasRunning else { return }
        let group = drained
        moonlightMediaTeardownQueue.async { [weak self] in
            blockingRegion("moonlight.mediaJoin")
            _ = group.wait(timeout: .now() + 1.5)
            self?.audioPlayer.stop()
            self?.frameMailbox.clear()
            self?.cursorMailbox.clear()
            self?.formatDescriptionMailbox.clear()
        }
    }

    private func signalWake() {
        guard wakeWriteFd >= 0 else { return }
        var byte: UInt8 = 1
        _ = withUnsafePointer(to: &byte) { Darwin.write(wakeWriteFd, $0, 1) }
    }

    private func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        var buf: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        withUnsafeMutableBytes(of: &buf) { raw in
            guard let ptr = raw.baseAddress else { return }
            while Darwin.read(wakeReadFd, ptr, raw.count) > 0 {}
        }
    }

    private func runLoop(
        config: MoonlightMediaConfig,
        videoFd: Int32,
        audioFd: Int32,
        videoAddr: MoonlightMediaAddress,
        audioAddr: MoonlightMediaAddress,
        audioPlayer: ScreenAudioPlayer
    ) {
        let decoder = makeVideoDecoder(config: config)
        let channels = max(config.audioChannels, 2)
        defer {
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
        while running.load(ordering: .acquiring) {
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
            onFatalError: { [weak self] in
                self?.fatalDecodeFlag.store(true, ordering: .releasing)
            }
        )
    }

    private func stepMediaLoop(context: MoonlightLoopContext, state: inout MoonlightLoopMetrics) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        sendPingsIfDue(nowNs: nowNs, context: context, state: &state)
        let desiredHdr = hdr10Enabled.load(ordering: .acquiring)
        if context.decoder.isStreamHdr10Enabled != desiredHdr {
            context.decoder.setStreamHdr10(desiredHdr)
        }
        if let fresh = idrRequestedCallback.take() {
            state.idrCallbackHeld = fresh
        }
        if fatalDecodeFlag.exchange(false, ordering: .acquiringAndReleasing) {
            context.decoder.reset()
            state.idrCallbackHeld?.callback()
        }
        drainDecodedEvents(&state)
        pollMediaSockets(context: context, state: &state)
        publishWindowIfDue(nowNs: nowNs, metrics: &state)
    }
}

private extension MoonlightMediaReceiver {
    func sendPingsIfDue(nowNs: UInt64, context: MoonlightLoopContext, state: inout MoonlightLoopMetrics) {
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

    func pollMediaSockets(context: MoonlightLoopContext, state: inout MoonlightLoopMetrics) {
        var pfds = (
            pollfd(fd: context.videoFd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: context.audioFd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeReadFd, events: Int16(POLLIN), revents: 0)
        )
        let nfds: nfds_t = wakeReadFd >= 0 ? 3 : 2
        let ready: Int32 = withUnsafeMutablePointer(to: &pfds) { ptr in
            ptr.withMemoryRebound(to: pollfd.self, capacity: 3) { pollPtr in
                Darwin.poll(pollPtr, nfds, 1)
            }
        }
        guard ready > 0 else { return }
        if (pfds.2.revents & Int16(POLLIN)) != 0 {
            drainWakePipe()
        }
        guard running.load(ordering: .acquiring) else { return }
        if (pfds.0.revents & Int16(POLLIN)) != 0 {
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
        if (pfds.1.revents & Int16(POLLIN)) != 0 {
            drainAudioSocket(
                fd: context.audioFd,
                reassembler: context.audioReassembler,
                opusDecoder: context.opusDecoder,
                audioPlayer: context.audioPlayer,
                metrics: &state
            )
        }
    }

    func drainDecodedEvents(_ metrics: inout MoonlightLoopMetrics) {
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
}
