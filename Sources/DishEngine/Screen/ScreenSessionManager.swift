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

package extension ScreenSessionManager {

    // MARK: - Projected Views & Configuration

    var onEvent: (@MainActor (ScreenUiEvent) -> Void)? {
        get { runtime.onEvent }
        set { runtime.onEvent = newValue }
    }

    var telemetry: ScreenTelemetryStore {
        closeWatch.telemetry
    }

    var pictureHoldingScreenAwake: Bool {
        closeWatch.pictureHoldingScreenAwake
    }

    var activeSoundPcId: String? {
        audioRoute.activeSoundPcId
    }

    var nowPlayingPausedPcId: String? {
        audioRoute.nowPlayingPausedPcId
    }

    var preferredDestinationByPc: [String: String] {
        castController.preferredDestinationByPc
    }

    var castOverlayModeByPc: [String: CastOverlayMode] {
        castController.castOverlayModeByPc
    }

    var pcSessionStates: [String: ScreenPcState] {
        multiStream.pcSessionStates
    }

    var activeAudioRouteByPc: [String: StreamAudioRouteV8] {
        multiStream.activeAudioRouteByPc
    }

    var activeAudioSourceByPc: [String: ScreenAudioSourceV8] {
        multiStream.activeAudioSourceByPc
    }

    var activePictureFrameSource: PictureFrameSource? {
        mediaHost.activeFrameSource(for: activePicturePcId)
    }

    var enableAudioHardware: Bool {
        get { mediaHost.enableAudioHardware }
        set { mediaHost.enableAudioHardware = newValue }
    }

    var closeAppWatchDuration: TimeInterval {
        get { closeWatch.closeAppWatchDuration }
        set { closeWatch.closeAppWatchDuration = newValue }
    }

    func updateDisplayMetrics(_ metrics: ScreenDisplayMetrics) {
        if displayMetrics != metrics {
            displayMetrics = metrics
        }
    }

    func updateNowPlayingTitle(_ title: String) {
        audioRoute.updateTitle(title)
    }

    func updateAcceptLanguage(_ language: String?) {
        acceptLanguage = language
    }

    func snapshot(for pcId: String) -> PcScreenSnapshot {
        snapshots[pcId] ?? PcScreenSnapshot()
    }

    func rawTelemetrySnapshot(for pcId: String) -> ScreenStreamStats {
        closeWatch.rawTelemetrySnapshot(for: pcId)
    }

    func setLocalAudioMuted(_ muted: Bool, for pcId: String) {
        mediaHost.setLocalAudioMuted(muted, for: pcId)
    }

    func audioPlayerHealth(for pcId: String) -> AudioHealthMetrics {
        mediaHost.audioPlayerHealth(for: pcId)
    }

    func takeActiveVideoFormatDescription() -> CMVideoFormatDescription? {
        activeVideoFormatDescription(for: activePicturePcId)
    }

    func activeVideoFormatBox(for pcId: String? = nil) -> VideoFormatDescriptionBox? {
        mediaHost.activeVideoFormatBox(for: pcId ?? activePicturePcId)
    }

    func activeVideoFormatDescription(for pcId: String? = nil) -> CMVideoFormatDescription? {
        activeVideoFormatBox(for: pcId)?.formatDescription
    }

    func takeLatestDecodedPictureFrame() -> DecodedPictureFrame? {
        takeLatestPictureFrameWithHdr().map { DecodedPictureFrame(buffer: $0.buffer, isHdr10: $0.isHdr10) }
    }

    func takeLatestPictureFrame() -> CVPixelBuffer? {
        takeLatestPictureFrameWithHdr()?.buffer
    }

    func takeLatestPictureFrameWithHdr() -> (buffer: CVPixelBuffer, isHdr10: Bool)? {
        guard let taken = mediaHost.takeLatestFrameWithHdr(for: activePicturePcId) else { return nil }
        closeWatch.noteFrameAdvanced(framesPosted: taken.framesPosted)
        return taken.frame
    }

    func telemetrySnapshot(for pcId: String? = nil) -> ScreenTelemetrySnapshot {
        guard let targetId = pcId ?? activePicturePcId ?? audioRoute.activeSoundPcId else {
            return ScreenTelemetrySnapshot()
        }
        return mediaHost.telemetrySnapshot(for: targetId, stream: snapshots[targetId]?.state?.stream)
    }

    func diagnosticTrackers(
        for pcId: String,
        lossPercent: Double
    ) -> (startedSecondsAgo: TimeInterval, highLossDurationSeconds: TimeInterval, consecutiveDecodeFailures: Int) {
        closeWatch.diagnosticTrackers(for: pcId, lossPercent: lossPercent, isActivePicture: activePicturePcId == pcId)
    }

    func recordDecodeFailure(for pcId: String, failed: Bool) {
        closeWatch.recordDecodeFailure(for: pcId, failed: failed)
    }

    func isHoldingSoundAlone(on pcId: String) -> Bool {
        audioRoute.isHoldingSoundAlone(on: pcId, state: snapshots[pcId]?.state)
    }

    func backgroundKeptConnectionIds() -> Set<String> {
        audioRoute.backgroundKeptConnectionIds { snapshots[$0]?.state }
    }

    func currentPictureStatus() -> PicturePillStatus? {
        guard let pcId = activePicturePcId else { return nil }
        return closeWatch.currentPictureStatus(for: snapshots[pcId] ?? PcScreenSnapshot())
    }

    func consumeUiEvent(_ id: UUID) {
        guard pendingUiEvent?.id == id else { return }
        pendingUiEvent = runtime.queuedUiEvents.isEmpty ? nil : ScreenEventEnvelope(event: runtime.queuedUiEvents.removeFirst())
    }

    func emitEvent(_ event: ScreenUiEvent) {
        if pendingUiEvent == nil {
            pendingUiEvent = ScreenEventEnvelope(event: event)
        } else {
            runtime.queuedUiEvents.append(event)
        }
        runtime.onEvent?(event)
    }

    func clearMultiStreamConflict(for pcId: String) {
        multiStream.clearConflict(for: pcId)
    }

    func activeV8StreamId(for pcId: String) -> String? {
        multiStream.activeV8StreamId(for: pcId, state: snapshots[pcId]?.state)
    }

    func setPreferredDestination(_ target: String, on pcId: String) {
        castController.setPreferredDestination(target, on: pcId)
    }

    func cancelTargetPolling(for pcId: String) {
        castController.cancelTargetPolling(for: pcId)
    }

    func startTargetPolling(for pcId: String) {
        castController.startTargetPolling(for: pcId) { [weak self] targets in
            self?.updateSnapshot(for: pcId) { $0.targets = targets }
        }
    }

    func dismissStillRunningNotice(on pcId: String) {
        updateSnapshot(for: pcId) { snap in
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
            snap.stillRunningNoticeUntil = nil
        }
    }

    func clearAllPendingTiles() {
        for pcId in Array(snapshots.keys) where snapshots[pcId]?.pendingAppId != nil {
            updateSnapshot(for: pcId) { $0.pendingAppId = nil }
        }
    }

    func applyIncomingStats(_ stats: ScreenStreamStats, for pcId: String) {
        closeWatch.applyIncomingStats(stats, for: pcId, currentSnapshot: snapshot(for: pcId)) { hasPic, stalled, blocked in
            updateSnapshot(for: pcId) { snap in
                snap.hasPicture = hasPic
                snap.stalled = stalled
                snap.videoBlocked = blocked
            }
        }
    }
}

extension ScreenSessionManager {
    var mediaClients: [String: ScreenMediaClient] {
        mediaHost.clients
    }

    var activeStreamIds: [String: UInt32] {
        mediaHost.activeStreamIds
    }

    var lastTelemetryPublishAt: [String: Date] {
        get { closeWatch.lastTelemetryPublishAt }
        set { closeWatch.lastTelemetryPublishAt = newValue }
    }
}
