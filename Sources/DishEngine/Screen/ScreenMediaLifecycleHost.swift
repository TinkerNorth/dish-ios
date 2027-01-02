// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import Foundation
import Synchronization

private final class StatsPullGate: Sendable {
    let pending = Atomic<Bool>(false)
}

/// Owns the per-PC UDP 9880 `ScreenMediaClient` pool, active stream IDs,
/// `CMVideoFormatDescription` retention, and lock-free `PictureFrameSource`
/// passthrough to the RT Metal render thread (zero locks, zero `@MainActor`
/// frame hops).
@MainActor
package final class ScreenMediaLifecycleHost {
    package typealias MediaClientFactory = @MainActor (_ pairingKey: Data, _ callbacks: ScreenMediaCallbacks) -> ScreenMediaClient?

    private let restGateway: any ScreenRestGateway
    private let mediaFactory: MediaClientFactory
    package var enableAudioHardware = true

    package private(set) var clients: [String: ScreenMediaClient] = [:]
    package private(set) var activeStreamIds: [String: UInt32] = [:]
    private var cachedFormatDescriptions: [String: VideoFormatDescriptionBox] = [:]
    private var statsPullPending: [String: StatsPullGate] = [:]

    package init(
        restGateway: any ScreenRestGateway,
        mediaFactory: @escaping MediaClientFactory = { key, callbacks in
            ScreenMediaClient(pairingKey: key, callbacks: callbacks)
        }
    ) {
        self.restGateway = restGateway
        self.mediaFactory = mediaFactory
    }

    isolated deinit {
        for client in clients.values {
            client.stopAsync()
        }
    }

    package var activeClientPcIds: [String] {
        Array(clients.keys)
    }

    package func hasClient(for pcId: String) -> Bool {
        clients[pcId] != nil
    }

    package func activeFrameSource(for pcId: String?) -> PictureFrameSource? {
        guard let pcId, let client = clients[pcId] else { return nil }
        return client.frameSource
    }

    package func activeVideoFormatBox(for pcId: String?) -> VideoFormatDescriptionBox? {
        guard let pcId else { return nil }
        guard let client = clients[pcId] else {
            cachedFormatDescriptions.removeValue(forKey: pcId)
            return nil
        }
        if let fresh = client.formatDescriptionMailbox.takeLatest() {
            cachedFormatDescriptions[pcId] = fresh
        }
        return cachedFormatDescriptions[pcId]
    }

    package func takeLatestFrameWithHdr(
        for pcId: String?
    ) -> (frame: (buffer: CVPixelBuffer, isHdr10: Bool), framesPosted: Int64)? {
        guard let pcId,
              let client = clients[pcId],
              let frame = client.frameMailbox.takeLatestFrame() else { return nil }
        return (frame, client.frameMailbox.framesPosted)
    }

    package func framesPosted(for pcId: String) -> Int64? {
        clients[pcId]?.frameMailbox.framesPosted
    }

    package func takeLatestStats(for pcId: String) -> ScreenStreamStats? {
        clients[pcId]?.takeLatestStats()
    }

    package func setLocalAudioMuted(_ muted: Bool, for pcId: String) {
        clients[pcId]?.audioPlayer.setLocalMuted(muted)
    }

    package func audioPlayerHealth(for pcId: String) -> AudioHealthMetrics {
        clients[pcId]?.audioPlayer.healthSnapshot() ?? .idle
    }

    package func updateAudioChannels(for pcId: String, channels: Int, audioEnabled: Bool) {
        clients[pcId]?.updateAudioChannelsAsync(channels, audioEnabled: audioEnabled)
    }

    package func prepareClient(
        for pcId: String,
        onStreamEnded: @escaping @MainActor (ScreenEndReason) -> Void,
        onPullStats: @escaping @MainActor () -> Void,
        onPollScreenState: @escaping @MainActor () -> Void,
        onDecoderFatalError: @escaping @MainActor () async -> Void,
        onAudioSystemStop: @escaping @MainActor () async -> Void
    ) -> ScreenMediaClient? {
        guard let key = restGateway.pairingKeyData(for: pcId) else { return nil }
        let gate = statsPullPending[pcId] ?? {
            let created = StatsPullGate()
            statsPullPending[pcId] = created
            return created
        }()
        let callbacks = ScreenMediaCallbacks(
            onStreamEnded: { reason in
                Task { @MainActor in onStreamEnded(reason) }
            },
            onStatsUpdated: {
                guard !gate.pending.exchange(true, ordering: .acquiringAndReleasing) else { return }
                Task { @MainActor in
                    gate.pending.store(false, ordering: .releasing)
                    onPullStats()
                }
            },
            onPollScreenState: {
                Task { @MainActor in onPollScreenState() }
            },
            onDecoderFatalError: {
                Task { @MainActor in await onDecoderFatalError() }
            },
            onAudioSystemStop: {
                Task { @MainActor in await onAudioSystemStop() }
            }
        )
        return mediaFactory(key, callbacks)
    }

    package func installPreparedClient(_ client: ScreenMediaClient, for pcId: String) {
        clients[pcId] = client
    }

    package func prepareViewerDescription(
        for pcId: String,
        alreadySelf: Bool,
        display: ScreenDisplayMetrics,
        link: ViewerLinkKind,
        quick: StreamQuickSettings,
        prepare: () -> ScreenMediaClient?
    ) -> (viewer: ScreenViewerDescription?, keepStreamId: UInt32?, preparedClient: ScreenMediaClient?) {
        if let existing = clients[pcId], let activeId = activeStreamIds[pcId], alreadySelf {
            let desc = existing.makeViewerDescription(display: display, link: link, quickSettings: quick)
            return (desc, activeId, nil)
        }
        teardown(for: pcId)
        let prepared = prepare()
        let desc = prepared?.makeViewerDescription(display: display, link: link, quickSettings: quick)
        return (desc, nil, prepared)
    }

    @discardableResult
    package func openMediaLane(
        stream: ScreenStreamDto,
        videoHere: Bool,
        audioEnabled: Bool,
        for pcId: String,
        prepare: () -> ScreenMediaClient?
    ) -> Bool {
        let link = restGateway.linkInfo(for: pcId)
        guard !link.hostIp.isEmpty else { return false }
        let client = clients[pcId] ?? prepare()
        guard let client else { return false }
        clients[pcId] = client
        let opened = client.openStreamAsync(
            hostIP: link.hostIp,
            stream: stream,
            videoEnabled: videoHere,
            audioEnabled: audioEnabled,
            enableAudioHardware: enableAudioHardware
        )
        if opened {
            client.publishDescriptorMetadata(
                from: stream,
                hostScreen: link.hostScreenCapabilities,
                hostSound: link.hostSoundCapabilities
            )
            activeStreamIds[pcId] = stream.id
            return true
        }
        teardown(for: pcId)
        return false
    }

    @discardableResult
    package func updateExistingOrOpen(
        stream: ScreenStreamDto,
        videoHere: Bool,
        audioEnabled: Bool,
        for pcId: String,
        prepare: () -> ScreenMediaClient?
    ) -> Bool {
        if activeStreamIds[pcId] == stream.id, let client = clients[pcId] {
            let link = restGateway.linkInfo(for: pcId)
            client.publishDescriptorMetadata(
                from: stream,
                hostScreen: link.hostScreenCapabilities,
                hostSound: link.hostSoundCapabilities
            )
            if !client.updateMediaAsync(
                stream: stream,
                videoEnabled: videoHere,
                audioEnabled: audioEnabled,
                enableAudioHardware: enableAudioHardware
            ) {
                teardown(for: pcId)
                return false
            }
            return true
        }
        return openMediaLane(
            stream: stream,
            videoHere: videoHere,
            audioEnabled: audioEnabled,
            for: pcId,
            prepare: prepare
        )
    }

    package func teardown(for pcId: String) {
        activeStreamIds.removeValue(forKey: pcId)
        statsPullPending.removeValue(forKey: pcId)
        cachedFormatDescriptions.removeValue(forKey: pcId)
        if let existing = clients.removeValue(forKey: pcId) {
            existing.stopAsync()
        }
    }

    package func telemetrySnapshot(
        for targetId: String,
        stream: ScreenStreamDto?
    ) -> ScreenTelemetrySnapshot {
        let link = restGateway.linkInfo(for: targetId)
        let encoderName = stream?.telemetry?.encoderName ?? link.hostScreenCapabilities.encoderName
        if let client = clients[targetId] {
            return client.telemetrySnapshot(encoderName: encoderName)
        }
        let meta = ScreenTelemetryMetadata(
            codec: stream?.video?.codec ?? stream?.telemetry?.codec ?? "",
            displayMode: stream?.video?.displayMode ?? stream?.telemetry?.displayMode
                ?? link.hostScreenCapabilities.strategyActive ?? "",
            strategyActive: stream?.telemetry?.strategyActive ?? link.hostScreenCapabilities.strategyActive ?? "",
            soundStrategyActive: stream?.audio?.soundStrategy ?? stream?.telemetry?.soundStrategyActive
                ?? link.hostSoundCapabilities.strategyActive ?? "",
            virtualRefreshHz: stream?.video?.virtualRefreshHz ?? 0,
            encoderName: encoderName,
            softwareEncoder: stream?.telemetry?.softwareEncoder ?? link.hostScreenCapabilities.softwareEncoder,
            streamHdr10: (stream?.video?.isHdr10 ?? false) || (stream?.telemetry?.hdr == "hdr10")
        )
        return ScreenTelemetrySnapshot(metadata: meta)
    }
}
