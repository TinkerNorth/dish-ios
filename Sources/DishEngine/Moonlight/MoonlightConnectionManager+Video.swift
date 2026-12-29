// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import DishCore
import Foundation

/// Full D-103/D-104 Moonlight video+audio streaming, live Fast Path 3 seamless
/// reconfiguration (`/resume` + RTSP `ANNOUNCE`), `0x010E HDR_MODE` lock-free
/// receiver wiring, and binary mTLS `/appasset` box-art fetching.
package extension MoonlightConnectionManager {

    /// Builds `MoonlightLaunchRequest` from resolved D-103 settings when video
    /// media is active or when a custom config resolver is installed; preserves
    /// lightweight defaults for controller-only tests with no resolver.
    internal func makeLaunchRequest(for attempt: MoonlightSessionAttempt, host: MoonlightHost) -> MoonlightLaunchRequest {
        if let resolver = resolveStreamConfig {
            let resolved = resolver(host.id, attempt.appId)
            attempt.streamConfig = resolved.config
            attempt.virtualDisplay = resolved.virtualDisplay
            attempt.doubleRefresh = resolved.doubleRefresh
            let cfg = resolved.config
            let modeStr = "\(cfg.width)x\(cfg.height)x\(cfg.fps)"
            return MoonlightLaunchRequest(
                appId: attempt.appId,
                rikey: attempt.rikey,
                rikeyId: attempt.rikeyId,
                mode: modeStr,
                surroundAudioInfo: MoonlightLaunchRequest.surroundInfo(channels: cfg.audioChannels),
                localAudioPlayMode: attempt.wantsVideoMedia ? 0 : 1,
                hdrMode: cfg.hdr10,
                virtualDisplay: resolved.virtualDisplay,
                doubleRefresh: resolved.doubleRefresh
            )
        }
        return MoonlightLaunchRequest(appId: attempt.appId, rikey: attempt.rikey, rikeyId: attempt.rikeyId)
    }

    /// Fetches authenticated binary PNG/JPEG/WebP app cover art from a paired
    /// Sunshine / Apollo / Vibepollo / Wolf PC via mTLS `/appasset` (`D-104`),
    /// enforcing `<= 4 MiB` and magic-byte validation.
    func fetchAppAsset(for hostId: String, appId: String) async -> Data? {
        guard let host = hostFor(hostId) else { return nil }
        let request = MoonlightUrls.appAsset(host.endpoint, appId: appId, uniqueId: uniqueId, nonce: nonce())
        let reply = await gateway.getSecure(request, hostId: hostId)
        guard reply.ok, AppArtworkValidation.isValidImagePayload(reply.bodyData) else { return nil }
        return reply.bodyData
    }

    /// Launches or resumes a Moonlight app with full RTP video+audio reception
    /// feeding `PictureSurfaceView` via `MoonlightMediaReceiver` (`D-103`).
    func startVideoStream(hostId: String, appId: String) {
        userDisconnectedHosts.remove(hostId)
        serialized { [weak self] in
            await self?.openVideoSession(hostId: hostId, appId: appId, switching: false)
        }
    }

    /// Fast Path 3 live mid-stream reconfiguration on Moonlight/Sunshine/Apollo:
    /// keeps the Play surface mounted (`isSwitchingVideoStream = true`) while
    /// reconnecting `/resume` + RTSP `ANNOUNCE`/`PLAY` with updated settings.
    func reconfigureLiveVideoStream(hostId: String) {
        guard activeVideoHostId == hostId, let appId = activeVideoAppId else { return }
        isSwitchingVideoStream = true
        serialized { [weak self] in
            guard let self else { return }
            await openVideoSession(hostId: hostId, appId: appId, switching: true)
            isSwitchingVideoStream = false
        }
    }

    /// Leaves the active Moonlight video stream cleanly (leaving the app running).
    func stopVideoStream(hostId: String) {
        serialized { [weak self] in
            guard let self else { return }
            isSwitchingVideoStream = false
            if activeVideoHostId == hostId {
                detachMediaReceiver(for: hostId, notifyClose: true)
            }
            if let conn = connections[hostId], conn.padCount == 0 {
                await run(conn.apply(.stopRequested), on: conn)
                publishSessionHosts()
            }
        }
    }

    /// Lock-free frame & cursor source for `PictureSurfaceView` while streaming a Moonlight PC.
    var activeVideoFrameSource: PictureFrameSource? {
        activeMediaReceiver?.frameSource
    }

    /// Latest VideoToolbox `CMVideoFormatDescription` for tvOS `AVDisplayCriteria`.
    func activeVideoFormatDescription() -> CMVideoFormatDescription? {
        guard let receiver = activeMediaReceiver else {
            cachedVideoFormatDescription = nil
            return nil
        }
        if let fresh = receiver.formatDescriptionMailbox.takeLatest() {
            cachedVideoFormatDescription = fresh
        }
        return cachedVideoFormatDescription?.formatDescription
    }

    /// Target refresh rate & live HDR10 flag for tvOS `AVDisplayCriteria`.
    func activeVideoDisplaySignal() -> (refreshHz: Int, isHdr10: Bool)? {
        guard let receiver = activeMediaReceiver, let config = activeVideoConfig else { return nil }
        return (refreshHz: max(config.fps, 24), isHdr10: receiver.hdr10Enabled.get())
    }

    /// Lock-free 2 Hz stats snapshot for Telemetry HUD on a live Moonlight video stream.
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

    var isLocalAudioMuted: Bool {
        activeMediaReceiver?.isLocalMuted ?? false
    }

    func setLocalAudioMuted(_ muted: Bool) {
        activeMediaReceiver?.setLocalMuted(muted)
    }

    func audioHealthSnapshot() -> AudioHealthMetrics {
        activeMediaReceiver?.audioHealthSnapshot() ?? .idle
    }

    private func openVideoSession(hostId: String, appId: String, switching: Bool) async {
        guard let host = hostFor(hostId) else { return }
        let title = hostApps[hostId]?.first(where: { $0.id == appId })?.title ?? appId
        rememberApp(hostId: hostId, appId: appId, appName: title)
        let conn = findOrCreate(host)
        conn.updateHost(host)
        if let otherHostId = activeVideoHostId, otherHostId != hostId {
            detachMediaReceiver(for: otherHostId, notifyClose: false)
        }
        let prevAppId = conn.sessionAppId ?? attempts[host.id]?.appId
        let changingApp = !switching && prevAppId != nil && prevAppId != appId
        let wasActiveVideo = activeVideoHostId == hostId
        if switching || wasActiveVideo {
            isSwitchingVideoStream = true
        }
        defer { finishVideoOpenDefer(hostId: hostId, switching: switching, wasActiveVideo: wasActiveVideo) }
        if conn.hasSession {
            await stopExistingVideoSession(conn: conn, host: host, cancelApp: changingApp)
        }
        let attempt = MoonlightSessionAttempt()
        attempt.appId = appId
        attempt.appName = title
        attempt.rikey = random(Self.rikeyLength)
        attempt.rikeyId = Self.rikeyId(from: random(4))
        attempt.wantsVideoMedia = true
        attempts[host.id] = attempt
        await run(conn.apply(switching ? .resumeRequested : .startRequested), on: conn)
    }

    private func finishVideoOpenDefer(hostId: String, switching: Bool, wasActiveVideo: Bool) {
        guard !switching else { return }
        isSwitchingVideoStream = false
        if wasActiveVideo, activeVideoHostId == nil {
            onVideoSurfaceEvent?(false, hostId)
        }
    }

    private func stopExistingVideoSession(conn: MoonlightConnection, host: MoonlightHost, cancelApp: Bool) async {
        detachMediaReceiver(for: host.id, notifyClose: false)
        attempts[host.id]?.lastPadLeftLive = false
        await run(conn.apply(.stopRequested), on: conn)
        if cancelApp {
            _ = await cancelHostApp(host)
        }
    }

    internal func attachMediaReceiver(for conn: MoonlightConnection, attempt: MoonlightSessionAttempt, ports: MoonlightStreamPorts) {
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

    internal func detachMediaReceiver(for hostId: String, notifyClose: Bool) {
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

struct MoonlightDiffKey: Equatable {
    let id: String
    let name: String
    let address: String
    let httpPort: UInt16
    let httpsPort: UInt16
    let uniqueId: String
    let manual: Bool
}

func moonlightDiffKeys(_ hosts: [MoonlightHost]) -> [MoonlightDiffKey] {
    hosts.map {
        MoonlightDiffKey(
            id: $0.id,
            name: $0.name,
            address: $0.address,
            httpPort: $0.httpPort,
            httpsPort: $0.httpsPort,
            uniqueId: $0.uniqueId,
            manual: $0.manual
        )
    }
}
