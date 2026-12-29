// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import DishCore
import Foundation
import Observation

/// Thin `@MainActor` Screen Engine facade composing 7 single-owner collaborators
/// over constructor-injected `ScreenRestGateway` and `ScreenHostBridge`
/// (0 mutable bridge closures, 0 discarded `ScreenSessionReducer` effects).
@MainActor
@Observable
package final class ScreenSessionManager: ScreenSessionStateOwner {
    package static let closeAppWatchSeconds: TimeInterval = ScreenAppCloseAndWatchCoordinator.closeAppWatchSeconds
    package static let overlayAutoHideSeconds: TimeInterval = PlayOverlayController.defaultAutoHideSeconds

    package private(set) var snapshots: [String: PcScreenSnapshot] = [:]
    package private(set) var activePicturePcId: String?
    package private(set) var pendingUiEvent: ScreenEventEnvelope?
    package private(set) var displayMetrics = ScreenDisplayMetrics()

    @ObservationIgnored package let restGateway: any ScreenRestGateway
    @ObservationIgnored package let hostBridge: any ScreenHostBridge
    @ObservationIgnored package let mediaHost: ScreenMediaLifecycleHost
    @ObservationIgnored package let multiStream: ScreenMultiStreamCoordinator
    @ObservationIgnored package let audioRoute: ScreenAudioRouteController
    @ObservationIgnored package let castController: ScreenCastController
    @ObservationIgnored package let closeWatch: ScreenAppCloseAndWatchCoordinator
    @ObservationIgnored package let reconfigurator: StreamSettingsReconfigurator
    @ObservationIgnored let controlPlane: ScreenControlPlaneCoordinator
    @ObservationIgnored let executor: ScreenSessionExecutor
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var acceptLanguage: String?
    @ObservationIgnored private var runtime = RuntimeState()

    private struct RuntimeState {
        var onEvent: (@MainActor (ScreenUiEvent) -> Void)?
        var queuedUiEvents: [ScreenUiEvent] = []
    }

    package init(
        restGateway: any ScreenRestGateway,
        hostBridge: any ScreenHostBridge = InertScreenHostBridge(),
        nowPlaying: any NowPlayingControlling = defaultNowPlayingController(),
        audioOutput: any AudioOutputInfoProviding = SystemAudioOutputInfoProvider(),
        hardwareCaps: any HardwareCapabilitiesProviding = SystemHardwareCapabilitiesProvider(),
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.restGateway = restGateway
        self.hostBridge = hostBridge
        let media = ScreenMediaLifecycleHost(restGateway: restGateway)
        let multi = ScreenMultiStreamCoordinator(restGateway: restGateway)
        let audio = ScreenAudioRouteController(restGateway: restGateway, nowPlaying: nowPlaying, audioOutput: audioOutput)
        let cast = ScreenCastController(restGateway: restGateway)
        let watch = ScreenAppCloseAndWatchCoordinator(now: now)
        mediaHost = media
        multiStream = multi
        audioRoute = audio
        castController = cast
        closeWatch = watch
        reconfigurator = StreamSettingsReconfigurator(restGateway: restGateway, hardwareCaps: hardwareCaps)
        let plane = ScreenControlPlaneCoordinator(
            restGateway: restGateway,
            hostBridge: hostBridge,
            mediaHost: media,
            multiStream: multi,
            audioRoute: audio,
            castController: cast,
            closeWatch: watch
        )
        controlPlane = plane
        let exec = ScreenSessionExecutor(
            restGateway: restGateway,
            hostBridge: hostBridge,
            mediaHost: media,
            multiStream: multi,
            audioRoute: audio,
            closeWatch: watch,
            controlPlane: plane
        )
        executor = exec
        self.now = now
        exec.attachOwner(self)
        audio.wireNowPlaying(
            onResume: { [weak self] pcId in await self?.resumeSoundFromNowPlaying(on: pcId) },
            onPause: { [weak self] pcId in await self?.pauseSoundFromSystem(on: pcId, keepNowPlayingPaused: true) }
        )
    }

    package convenience init(
        wifi: WifiConnectionManager,
        hostBridge: any ScreenHostBridge = InertScreenHostBridge(),
        nowPlaying: any NowPlayingControlling = defaultNowPlayingController(),
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.init(restGateway: wifi.screenRestGateway, hostBridge: hostBridge, nowPlaying: nowPlaying, now: now)
    }

    // MARK: - Encapsulated Mutators for Same-Type Operations

    var currentAcceptLanguage: String? {
        acceptLanguage
    }

    func currentTime() -> Date {
        now()
    }

    func setActivePicturePc(_ pcId: String?) {
        activePicturePcId = pcId
    }

    func updateSnapshot(for pcId: String, _ mutate: (inout PcScreenSnapshot) -> Void) {
        var copy = snapshots[pcId] ?? PcScreenSnapshot()
        mutate(&copy)
        if copy != snapshots[pcId] {
            snapshots[pcId] = copy
        }
    }
}

extension ScreenSessionManager {

    // MARK: - Projected Views & Configuration

    package var onEvent: (@MainActor (ScreenUiEvent) -> Void)? {
        get { runtime.onEvent }
        set { runtime.onEvent = newValue }
    }

    package var telemetry: ScreenTelemetryStore {
        closeWatch.telemetry
    }

    package var pictureHoldingScreenAwake: Bool {
        closeWatch.pictureHoldingScreenAwake
    }

    package var activeSoundPcId: String? {
        audioRoute.activeSoundPcId
    }

    package var nowPlayingPausedPcId: String? {
        audioRoute.nowPlayingPausedPcId
    }

    package var preferredDestinationByPc: [String: String] {
        castController.preferredDestinationByPc
    }

    package var castOverlayModeByPc: [String: CastOverlayMode] {
        castController.castOverlayModeByPc
    }

    package var pcSessionStates: [String: ScreenPcState] {
        multiStream.pcSessionStates
    }

    package var activeAudioRouteByPc: [String: StreamAudioRouteV8] {
        multiStream.activeAudioRouteByPc
    }

    package var activeAudioSourceByPc: [String: ScreenAudioSourceV8] {
        multiStream.activeAudioSourceByPc
    }

    package var activePictureFrameSource: PictureFrameSource? {
        mediaHost.activeFrameSource(for: activePicturePcId)
    }

    var mediaClients: [String: ScreenMediaClient] {
        mediaHost.clients
    }

    var activeStreamIds: [String: UInt32] {
        mediaHost.activeStreamIds
    }

    package var enableAudioHardware: Bool {
        get { mediaHost.enableAudioHardware }
        set { mediaHost.enableAudioHardware = newValue }
    }

    package var closeAppWatchDuration: TimeInterval {
        get { closeWatch.closeAppWatchDuration }
        set { closeWatch.closeAppWatchDuration = newValue }
    }

    var lastTelemetryPublishAt: [String: Date] {
        get { closeWatch.lastTelemetryPublishAt }
        set { closeWatch.lastTelemetryPublishAt = newValue }
    }

    package func updateDisplayMetrics(_ metrics: ScreenDisplayMetrics) {
        if displayMetrics != metrics {
            displayMetrics = metrics
        }
    }

    package func updateNowPlayingTitle(_ title: String) {
        audioRoute.updateTitle(title)
    }

    package func updateAcceptLanguage(_ language: String?) {
        acceptLanguage = language
    }

    package func snapshot(for pcId: String) -> PcScreenSnapshot {
        snapshots[pcId] ?? PcScreenSnapshot()
    }

    package func rawTelemetrySnapshot(for pcId: String) -> ScreenStreamStats {
        closeWatch.rawTelemetrySnapshot(for: pcId)
    }

    package func setLocalAudioMuted(_ muted: Bool, for pcId: String) {
        mediaHost.setLocalAudioMuted(muted, for: pcId)
    }

    package func audioPlayerHealth(for pcId: String) -> AudioHealthMetrics {
        mediaHost.audioPlayerHealth(for: pcId)
    }

    package func takeActiveVideoFormatDescription() -> CMVideoFormatDescription? {
        activeVideoFormatDescription(for: activePicturePcId)
    }

    package func activeVideoFormatDescription(for pcId: String? = nil) -> CMVideoFormatDescription? {
        mediaHost.activeVideoFormatDescription(for: pcId ?? activePicturePcId)
    }

    package func takeLatestPictureFrame() -> CVPixelBuffer? {
        takeLatestPictureFrameWithHdr()?.buffer
    }

    package func takeLatestPictureFrameWithHdr() -> (buffer: CVPixelBuffer, isHdr10: Bool)? {
        guard let taken = mediaHost.takeLatestFrameWithHdr(for: activePicturePcId) else { return nil }
        closeWatch.noteFrameAdvanced(framesPosted: taken.framesPosted)
        return taken.frame
    }

    package func telemetrySnapshot(for pcId: String? = nil) -> ScreenTelemetrySnapshot {
        guard let targetId = pcId ?? activePicturePcId ?? audioRoute.activeSoundPcId else {
            return ScreenTelemetrySnapshot()
        }
        return mediaHost.telemetrySnapshot(for: targetId, stream: snapshots[targetId]?.state?.stream)
    }

    package func diagnosticTrackers(
        for pcId: String,
        lossPercent: Double
    ) -> (startedSecondsAgo: TimeInterval, highLossDurationSeconds: TimeInterval, consecutiveDecodeFailures: Int) {
        closeWatch.diagnosticTrackers(for: pcId, lossPercent: lossPercent, isActivePicture: activePicturePcId == pcId)
    }

    package func recordDecodeFailure(for pcId: String, failed: Bool) {
        closeWatch.recordDecodeFailure(for: pcId, failed: failed)
    }

    package func isHoldingSoundAlone(on pcId: String) -> Bool {
        audioRoute.isHoldingSoundAlone(on: pcId, state: snapshots[pcId]?.state)
    }

    package func backgroundKeptConnectionIds() -> Set<String> {
        audioRoute.backgroundKeptConnectionIds { snapshots[$0]?.state }
    }

    package func currentPictureStatus() -> PicturePillStatus? {
        guard let pcId = activePicturePcId else { return nil }
        return closeWatch.currentPictureStatus(for: snapshots[pcId] ?? PcScreenSnapshot())
    }

    package func consumeUiEvent(_ id: UUID) {
        guard pendingUiEvent?.id == id else { return }
        pendingUiEvent = runtime.queuedUiEvents.isEmpty ? nil : ScreenEventEnvelope(event: runtime.queuedUiEvents.removeFirst())
    }

    package func emitEvent(_ event: ScreenUiEvent) {
        if pendingUiEvent == nil {
            pendingUiEvent = ScreenEventEnvelope(event: event)
        } else {
            runtime.queuedUiEvents.append(event)
        }
        runtime.onEvent?(event)
    }

    package func clearMultiStreamConflict(for pcId: String) {
        multiStream.clearConflict(for: pcId)
    }

    package func activeV8StreamId(for pcId: String) -> String? {
        multiStream.activeV8StreamId(for: pcId, state: snapshots[pcId]?.state)
    }

    package func setPreferredDestination(_ target: String, on pcId: String) {
        castController.setPreferredDestination(target, on: pcId)
    }

    package func cancelTargetPolling(for pcId: String) {
        castController.cancelTargetPolling(for: pcId)
    }

    package func startTargetPolling(for pcId: String) {
        castController.startTargetPolling(for: pcId) { [weak self] targets in
            self?.updateSnapshot(for: pcId) { $0.targets = targets }
        }
    }

    package func dismissStillRunningNotice(on pcId: String) {
        updateSnapshot(for: pcId) { snap in
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
            snap.stillRunningNoticeUntil = nil
        }
    }

    package func clearAllPendingTiles() {
        for pcId in Array(snapshots.keys) where snapshots[pcId]?.pendingAppId != nil {
            updateSnapshot(for: pcId) { $0.pendingAppId = nil }
        }
    }

    package func applyIncomingStats(_ stats: ScreenStreamStats, for pcId: String) {
        closeWatch.applyIncomingStats(stats, for: pcId, currentSnapshot: snapshot(for: pcId)) { hasPic, stalled, blocked in
            updateSnapshot(for: pcId) { snap in
                snap.hasPicture = hasPic
                snap.stalled = stalled
                snap.videoBlocked = blocked
            }
        }
    }
}
