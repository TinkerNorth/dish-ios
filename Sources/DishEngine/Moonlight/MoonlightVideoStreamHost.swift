// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import DishCore
import Foundation
import Observation

/// Owns Moonlight RTP video+audio receiver lifecycle (`MoonlightMediaReceiver`),
/// live HDR10/format-description/telemetry reads, D-103 launch request assembly,
/// and `isSwitchingVideoStream` Fast Path 3 state.
@MainActor
@Observable
final class MoonlightVideoStreamHost {
    var activeVideoHostId: String?
    var activeVideoAppId: String?
    var activeVideoAppName: String?
    var isSwitchingVideoStream = false

    @ObservationIgnored var activeMediaReceiver: MoonlightMediaReceiver?
    @ObservationIgnored var activeVideoConfig: MoonlightStreamConfig?
    @ObservationIgnored private var cachedVideoFormatDescription: VideoFormatDescriptionBox?
    @ObservationIgnored var enableVideoAudioHardware = true
    @ObservationIgnored var resolveStreamConfig: (
        @MainActor (_ hostId: String, _ appId: String) -> (config: MoonlightStreamConfig, virtualDisplay: Bool, doubleRefresh: Bool)
    )?
    @ObservationIgnored var onVideoSurfaceEvent: (@MainActor (_ opened: Bool, _ hostId: String) -> Void)?

    var activeVideoFrameSource: PictureFrameSource? {
        activeMediaReceiver?.frameSource
    }

    var isLocalAudioMuted: Bool {
        activeMediaReceiver?.isLocalMuted ?? false
    }

    func setLocalAudioMuted(_ muted: Bool) {
        activeMediaReceiver?.setLocalMuted(muted)
    }

    func audioHealthSnapshot() -> AudioHealthMetrics {
        activeMediaReceiver?.audioHealthSnapshot() ?? .idle
    }

    func makeLaunchRequest(for attempt: MoonlightSessionAttempt, host: MoonlightHost) -> MoonlightLaunchRequest {
        if let resolver = resolveStreamConfig {
            let resolved = resolver(host.id, attempt.appId)
            attempt.streamConfig = resolved.config
            attempt.virtualDisplay = resolved.virtualDisplay
            attempt.doubleRefresh = resolved.doubleRefresh
            let cfg = resolved.config
            return MoonlightLaunchRequest(
                appId: attempt.appId,
                rikey: attempt.rikey,
                rikeyId: attempt.rikeyId,
                mode: "\(cfg.width)x\(cfg.height)x\(cfg.fps)",
                surroundAudioInfo: MoonlightLaunchRequest.surroundInfo(channels: cfg.audioChannels),
                localAudioPlayMode: attempt.wantsVideoMedia ? 0 : 1,
                hdrMode: cfg.hdr10,
                virtualDisplay: resolved.virtualDisplay,
                doubleRefresh: resolved.doubleRefresh
            )
        }
        return MoonlightLaunchRequest(appId: attempt.appId, rikey: attempt.rikey, rikeyId: attempt.rikeyId)
    }

    func activeVideoFormatBox() -> VideoFormatDescriptionBox? {
        guard let receiver = activeMediaReceiver else {
            cachedVideoFormatDescription = nil
            return nil
        }
        if let fresh = receiver.formatDescriptionMailbox.takeLatest() {
            cachedVideoFormatDescription = fresh
        }
        return cachedVideoFormatDescription
    }

    func activeVideoFormatDescription() -> CMVideoFormatDescription? {
        activeVideoFormatBox()?.formatDescription
    }

    func takeLatestDecodedVideoFrame() -> DecodedPictureFrame? {
        activeMediaReceiver?.frameMailbox.takeLatestFrame()
            .map { DecodedPictureFrame(buffer: $0.buffer, isHdr10: $0.isHdr10) }
    }

    func activeVideoDisplaySignal() -> (refreshHz: Int, isHdr10: Bool)? {
        guard let receiver = activeMediaReceiver, let config = activeVideoConfig else { return nil }
        return (refreshHz: max(config.fps, 24), isHdr10: receiver.hdr10Enabled.get())
    }

    func liveVideoStats() -> ScreenStreamStats {
        guard let receiver = activeMediaReceiver, let config = activeVideoConfig else {
            return ScreenStreamStats()
        }
        let snap = receiver.telemetrySeqlock.read(metadata: ScreenTelemetryMetadata(
            codec: Self.codecWireName(config.videoCodec),
            streamHdr10: receiver.hdr10Enabled.get()
        ))
        return ScreenStreamStats(
            width: config.width,
            height: config.height,
            fps: snap.fps > 0 ? snap.fps : config.fps,
            decodeMs: snap.clientDecodeUs > 0 ? Int((Double(snap.clientDecodeUs) / 1000.0).rounded()) : nil,
            bitsPerSecond: UInt64(max(snap.bitrateBps, 0)),
            codec: Self.codecWireName(config.videoCodec).uppercased(),
            hasPicture: receiver.frameMailbox.framesPosted > 0,
            hdr10: receiver.hdr10Enabled.get()
        )
    }

    func activeVideoTelemetrySnapshot() -> ScreenTelemetrySnapshot {
        guard let receiver = activeMediaReceiver, let config = activeVideoConfig else {
            return ScreenTelemetrySnapshot()
        }
        return receiver.telemetrySeqlock.read(metadata: ScreenTelemetryMetadata(
            codec: Self.codecWireName(config.videoCodec),
            streamHdr10: receiver.hdr10Enabled.get()
        ))
    }

    func attachMediaReceiver(for conn: MoonlightConnection, attempt: MoonlightSessionAttempt, ports: MoonlightStreamPorts) {
        guard let videoPort = ports.videoPort, let audioPort = ports.audioPort else { return }
        activeMediaReceiver?.stopAsync()
        let receiver = MoonlightMediaReceiver()
        let cfg = attempt.streamConfig
        let codec: ScreenVideoCodec = switch cfg.videoCodec {
        case .av1: .av1
        case .hevc: .hevc
        case .h264: .h264
        }
        let mediaConfig = MoonlightMediaConfig(
            hostIp: conn.host.address,
            videoPort: videoPort,
            audioPort: audioPort,
            videoPingPayload: ports.pingPayload.isEmpty ? nil : ports.pingPayload,
            audioPingPayload: ports.pingPayload.isEmpty ? nil : ports.pingPayload,
            videoCodec: codec,
            audioChannels: cfg.audioChannels,
            hdr10: cfg.hdr10,
            chroma444: cfg.chroma444,
            audioEncryptionKey: attempt.rikey,
            rikeyId: attempt.rikeyId,
            enableAudioHardware: enableVideoAudioHardware,
            startAudioMuted: cfg.startAudioMuted
        )
        receiver.setOnIdrRequested { [weak conn] in
            conn?.requestIdrFrame()
        }
        conn.setHdrModeHandler { [weak receiver] enabled, metadata in
            receiver?.setHdrMode(enabled: enabled, metadata: metadata)
        }
        if receiver.start(config: mediaConfig) {
            activeMediaReceiver = receiver
            activeVideoConfig = cfg
            activeVideoHostId = conn.id
            activeVideoAppId = attempt.appId
            activeVideoAppName = attempt.appName
            cachedVideoFormatDescription = nil
            onVideoSurfaceEvent?(true, conn.id)
        }
    }

    func detachMediaReceiver(for hostId: String, notifyClose: Bool) {
        activeMediaReceiver?.stopAsync()
        activeMediaReceiver = nil
        activeVideoConfig = nil
        cachedVideoFormatDescription = nil
        if activeVideoHostId == hostId {
            activeVideoHostId = nil
            activeVideoAppId = nil
            activeVideoAppName = nil
            if notifyClose {
                onVideoSurfaceEvent?(false, hostId)
            }
        }
    }

    private static func codecWireName(_ codec: MoonlightVideoCodec) -> String {
        switch codec {
        case .av1: "av1"
        case .hevc: "hevc"
        case .h264: "h264"
        }
    }
}
