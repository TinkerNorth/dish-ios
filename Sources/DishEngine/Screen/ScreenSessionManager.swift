// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import DishCore
import Foundation
import Observation

/// Narrow per-PC screen/sound snapshot observed by Play cards, PC detail, and
/// Play surface mappers without subscribing to 1 Hz RTT heartbeats or 2 Hz
/// live telemetry ticks.
package struct PcScreenSnapshot: Equatable {
    package var state: ScreenStateResponse?
    /// Full D-104 offline library apps fetched from `GET /api/screen/library`.
    package var libraryApps: [ScreenAppDto]
    package var scanningLibrary: Bool
    /// Active D-103 live mid-stream reconfiguration status pill (`Applying…` / `Switching…`).
    package var reconfiguringStatus: PictureReconfigureStatus?
    /// Coarse structural stream flags (`hasPicture`, `stalled`, `videoBlocked`)
    /// only; 2 Hz live metrics live in `ScreenTelemetryStore`.
    package var hasPicture: Bool
    package var stalled: Bool
    package var videoBlocked: Bool
    package var targets: ScreenTargetsResponse
    package var pendingAppId: String?
    package var closingAppIds: Set<String>
    package var stillRunningAppId: String?
    package var stillRunningAppName: String?
    package var stillRunningNoticeUntil: Date?
    package var soundErrorNoticeUntil: Date?
    package var soundOffNoticeUntil: Date?
    package var lastReportedEndedEpoch: UInt32
    package var pictureFailedNotice: Bool

    package init(
        state: ScreenStateResponse? = nil,
        libraryApps: [ScreenAppDto] = [],
        scanningLibrary: Bool = false,
        reconfiguringStatus: PictureReconfigureStatus? = nil,
        hasPicture: Bool = false,
        stalled: Bool = false,
        videoBlocked: Bool = false,
        targets: ScreenTargetsResponse = ScreenTargetsResponse(),
        pendingAppId: String? = nil,
        closingAppIds: Set<String> = [],
        stillRunningAppId: String? = nil,
        stillRunningAppName: String? = nil,
        stillRunningNoticeUntil: Date? = nil,
        soundErrorNoticeUntil: Date? = nil,
        soundOffNoticeUntil: Date? = nil,
        lastReportedEndedEpoch: UInt32 = 0,
        pictureFailedNotice: Bool = false
    ) {
        self.state = state
        self.libraryApps = libraryApps
        self.scanningLibrary = scanningLibrary
        self.reconfiguringStatus = reconfiguringStatus
        self.hasPicture = hasPicture
        self.stalled = stalled
        self.videoBlocked = videoBlocked
        self.targets = targets
        self.pendingAppId = pendingAppId
        self.closingAppIds = closingAppIds
        self.stillRunningAppId = stillRunningAppId
        self.stillRunningAppName = stillRunningAppName
        self.stillRunningNoticeUntil = stillRunningNoticeUntil
        self.soundErrorNoticeUntil = soundErrorNoticeUntil
        self.soundOffNoticeUntil = soundOffNoticeUntil
        self.lastReportedEndedEpoch = lastReportedEndedEpoch
        self.pictureFailedNotice = pictureFailedNotice
    }
}

/// One-shot user-visible screen/sound event emitted by `ScreenSessionManager`
/// for the shell to present as a tier-4 toast or open/close the play surface.
package enum ScreenUiEvent: Equatable {
    case openPictureSurface(pcId: String)
    case closePictureSurface(pcId: String)
    case soundEnded(pcId: String, pcName: String, reason: ScreenEndReason)
    case controllersAutoBound(pcId: String, pcName: String, slotIds: [String])
    case pictureFailed(pcId: String)
    case soundFailed(pcId: String)
    case nothingPlayable(pcId: String)
    case castTargetGone(pcId: String, targetId: String, targetName: String?)
    case multiStreamFailed(pcId: String, code: String, fallbackDisplayId: String?, maxVirtualDisplays: Int?)
}

/// Coordinates Protocol 6 `/api/screen` control-plane state, live UDP 9880
/// `ScreenMediaClient`s, background sound-alone survival, Now Playing controls,
/// 2 s Cast target polling, D-96 zero-chrome-at-rest command overlay, 2 Hz
/// leaf telemetry publishing, and 10-minute still-picture wake-lock lapsing.
@MainActor
@Observable
package final class ScreenSessionManager {

    /// 10-minute still-picture wake-lock lapse (D-91).
    static let stillPictureLapseSeconds: TimeInterval = 600
    /// 8-second graceful app-close wait before escalating to `Force close` (D-96).
    package static let closeAppWatchSeconds: TimeInterval = 8
    /// 3-second transient banner notice window (`Couldn't play the sound`, `Sound off`).
    static let transientNoticeSeconds: TimeInterval = 3
    /// 4-second video-player command overlay auto-hide delay (D-96).
    package static let overlayAutoHideSeconds: TimeInterval = 4
    /// 500 ms (2 Hz) telemetry publication cadence to leaf HUD observers (D-96).
    static let telemetryPublishIntervalSeconds: TimeInterval = 0.5

    package internal(set) var snapshots: [String: PcScreenSnapshot] = [:]
    /// PC currently showing its picture on this device; nil when none.
    package internal(set) var activePicturePcId: String?
    /// True while a picture stream is actively moving (holds display awake;
    /// lapses after 10 minutes with zero new decoded frames).
    package internal(set) var pictureHoldingScreenAwake = false
    /// PC currently holding background-eligible sound alone, or paired with picture.
    package internal(set) var activeSoundPcId: String?
    /// True when the last sound pause came from Lock Screen / Control Center
    /// so Now Playing stays visible in `.paused` state while PC stays live.
    package internal(set) var nowPlayingPausedPcId: String?
    /// D-96 zero-chrome-at-rest: starts `false` when live video plays; summoned
    /// on demand by tap/handle/Esc and auto-dismisses after 4 s idle.
    package internal(set) var pictureOverlayVisible = false
    /// Canonical LIFO Play overlay stack driving command bar, submenus, and confirmations.
    package internal(set) var playOverlayStack = PlayOverlayStack()
    /// Latest unconsumed one-shot UI event for `ShellObserversLayer`.
    package internal(set) var pendingUiEvent: ScreenEventEnvelope?
    /// Live probed display geometry, max refresh rate, EDR headroom, and HDR modes (`D-103`).
    package internal(set) var displayMetrics = ScreenDisplayMetrics()
    /// Selected destination override (`"self"` or `"cast:<id>"`) per PC for Play Card destination pill.
    package internal(set) var preferredDestinationByPc: [String: String] = [:]
    /// Chromecast receiver HUD overlay mode tracked per PC.
    package internal(set) var castOverlayModeByPc: [String: CastOverlayMode] = [:]
    /// Pure Protocol v8 control-plane state per PC driven by `ScreenSessionReducer` (`arch/03`).
    package internal(set) var pcSessionStates: [String: ScreenPcState] = [:]
    /// Active Protocol 8 audio route (`with_stream | device_only | pc_only | both | off`) per PC.
    package internal(set) var activeAudioRouteByPc: [String: StreamAudioRouteV8] = [:]
    /// Active Protocol 8 audio capture source (`system_default | app_process | exclude_voice`) per PC.
    package internal(set) var activeAudioSourceByPc: [String: ScreenAudioSourceV8] = [:]

    /// Backwards-compatible mirror of `!pictureOverlayVisible`.
    package var picturePillHidden: Bool {
        !pictureOverlayVisible
    }

    /// Isolated 2 Hz telemetry leaf store (never observed by `PlayCover` root).
    @ObservationIgnored package let telemetry = ScreenTelemetryStore()
    @ObservationIgnored var rawTelemetry: [String: ScreenStreamStats] = [:]
    @ObservationIgnored var lastTelemetryPublishAt: [String: Date] = [:]
    @ObservationIgnored var statsPullPending: [String: AtomicBool] = [:]
    @ObservationIgnored var telemetryTimerTask: Task<Void, Never>?
    @ObservationIgnored let wifi: WifiConnectionManager
    @ObservationIgnored let nowPlaying: any NowPlayingControlling
    @ObservationIgnored let now: @MainActor () -> Date
    @ObservationIgnored var nowPlayingTitle = "PC sound"
    @ObservationIgnored var acceptLanguage: String?
    @ObservationIgnored package var enableAudioHardware = true
    /// Configurable close-watch grace duration (defaults to D-96 8 s; tests may shrink).
    @ObservationIgnored package var closeAppWatchDuration: TimeInterval = ScreenSessionManager.closeAppWatchSeconds
    /// Configurable overlay auto-hide duration (defaults to D-96 4 s; tests may shrink).
    @ObservationIgnored package var overlayAutoHideDuration: TimeInterval = ScreenSessionManager.overlayAutoHideSeconds
    @ObservationIgnored package var onEvent: (@MainActor (ScreenUiEvent) -> Void)?
    @ObservationIgnored var isSceneActive: @MainActor () -> Bool = { true }
    @ObservationIgnored var currentLinkKind: @MainActor () -> ViewerLinkKind = { .wifi }
    @ObservationIgnored var quickSettingsForPc: @MainActor (String) -> StreamQuickSettings = { _ in .defaults }
    @ObservationIgnored var resolvedSettingsForStream: (@MainActor (_ pcId: String, _ appId: String?) -> StreamQuickSettings)?
    @ObservationIgnored var autoBindUnboundControllers: @MainActor (String) -> [String] = { _ in [] }
    @ObservationIgnored var undoAutoBoundControllers: @MainActor ([String]) -> Void = { _ in }
    @ObservationIgnored var onPictureSessionEnded: (@MainActor (_ pcId: String) -> Void)?
    @ObservationIgnored var hasExternalActivePicture: @MainActor () -> Bool = { false }

    @ObservationIgnored var mediaClients: [String: ScreenMediaClient] = [:]
    @ObservationIgnored var libraryEtags: [String: String] = [:]
    @ObservationIgnored var cachedFormatDescriptions: [String: VideoFormatDescriptionBox] = [:]
    @ObservationIgnored var activeStreamIds: [String: UInt32] = [:]
    @ObservationIgnored var activeV8StreamIds: [String: String] = [:]
    @ObservationIgnored var queuedUiEvents: [ScreenUiEvent] = []
    @ObservationIgnored var stateGeneration: [String: UInt64] = [:]
    @ObservationIgnored var refreshTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var targetPollTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var closeWatchTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var stillPictureTask: Task<Void, Never>?
    @ObservationIgnored var overlayHideTask: Task<Void, Never>?
    @ObservationIgnored var overlayTimerGeneration: UInt64 = 0
    @ObservationIgnored var bannerNoticeTask: Task<Void, Never>?
    @ObservationIgnored var overlayPaused = false
    @ObservationIgnored var voiceOverActive = false
    @ObservationIgnored var lastPictureFrameCount: Int64 = 0
    @ObservationIgnored var lastPictureFrameTime = Date()
    @ObservationIgnored var checkedStaleViewer: Set<String> = []
    @ObservationIgnored var lastSoundOnlyViewerPcId: String?
    @ObservationIgnored var closingPicturePcIds: Set<String> = []
    @ObservationIgnored var pendingSoundResumePcId: String?
    @ObservationIgnored var lastPausedSoundPcId: String?
    @ObservationIgnored var streamStartedAtByPc: [String: Date] = [:]
    @ObservationIgnored var highLossSinceByPc: [String: Date] = [:]
    @ObservationIgnored var decodeFailureCountByPc: [String: Int] = [:]

    package init(
        wifi: WifiConnectionManager,
        nowPlaying: any NowPlayingControlling = defaultNowPlayingController(),
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.wifi = wifi
        self.nowPlaying = nowPlaying
        self.now = now
        wireNowPlaying()
    }

    // MARK: - Scene & Wiring

    package func updateDisplayMetrics(_ metrics: ScreenDisplayMetrics) {
        guard displayMetrics != metrics else { return }
        displayMetrics = metrics
    }

    package func updateNowPlayingTitle(_ title: String) {
        nowPlayingTitle = title
        syncNowPlaying()
    }

    package func updateAcceptLanguage(_ language: String?) {
        acceptLanguage = language
    }

    package func snapshot(for pcId: String) -> PcScreenSnapshot {
        snapshots[pcId] ?? PcScreenSnapshot()
    }

    package func rawTelemetrySnapshot(for pcId: String) -> ScreenStreamStats {
        rawTelemetry[pcId] ?? ScreenStreamStats()
    }

    /// Bumps the per-PC state generation and cancels any in-flight `GET /api/screen`
    /// so a stale refresh started before a write or reconnect can never overwrite
    /// newer state or tear down a freshly started stream.
    @discardableResult
    func bumpStateGeneration(for pcId: String) -> UInt64 {
        refreshTasks.removeValue(forKey: pcId)?.cancel()
        let next = (stateGeneration[pcId] ?? 0) &+ 1
        stateGeneration[pcId] = next
        return next
    }

    /// Direct lock-free frame + cursor mailbox handle for the active PC's
    /// dedicated RT Metal render thread (zero `@MainActor` / `@Observable`
    /// polling at 60–120 Hz).
    package var activePictureFrameSource: PictureFrameSource? {
        guard let pcId = activePicturePcId, let client = mediaClients[pcId] else { return nil }
        return client.frameSource
    }

    /// Latest `CMVideoFormatDescription` from VideoToolbox for the active PC,
    /// consumed by tvOS `TVDisplayModeController` to configure `AVDisplayCriteria`.
    package func takeActiveVideoFormatDescription() -> CMVideoFormatDescription? {
        activeVideoFormatDescription(for: activePicturePcId)
    }

    package func setLocalAudioMuted(_ muted: Bool, for pcId: String) {
        mediaClients[pcId]?.audioPlayer.setLocalMuted(muted)
    }

    /// Returns sustained high-loss duration, elapsed stream age, and decode
    /// failure counts for `StreamDiagnosticClassifier` (`D-102`).
    package func diagnosticTrackers(
        for pcId: String,
        lossPercent: Double
    ) -> (startedSecondsAgo: TimeInterval, highLossDurationSeconds: TimeInterval, consecutiveDecodeFailures: Int) {
        let current = now()
        if activePicturePcId == pcId {
            if streamStartedAtByPc[pcId] == nil {
                streamStartedAtByPc[pcId] = current
            }
        } else {
            streamStartedAtByPc.removeValue(forKey: pcId)
            highLossSinceByPc.removeValue(forKey: pcId)
        }
        let startedAge = streamStartedAtByPc[pcId].map { max(0, current.timeIntervalSince($0)) } ?? 0
        if lossPercent > StreamDiagnosticClassifier.sustainedLossThresholdPercent {
            if highLossSinceByPc[pcId] == nil {
                highLossSinceByPc[pcId] = current
            }
        } else {
            highLossSinceByPc.removeValue(forKey: pcId)
        }
        let highLossDuration = highLossSinceByPc[pcId].map { max(0, current.timeIntervalSince($0)) } ?? 0
        let failures = decodeFailureCountByPc[pcId] ?? 0
        return (startedAge, highLossDuration, failures)
    }

    package func recordDecodeFailure(for pcId: String, failed: Bool) {
        if failed {
            decodeFailureCountByPc[pcId] = (decodeFailureCountByPc[pcId] ?? 0) + 1
        } else {
            decodeFailureCountByPc.removeValue(forKey: pcId)
        }
    }

    /// Lock-free pull of the latest decoded `CVPixelBuffer` for the active
    /// picture surface, safe to call directly from `PictureSurfaceView`'s
    /// `CADisplayLink` on the main thread.
    package func takeLatestPictureFrame() -> CVPixelBuffer? {
        takeLatestPictureFrameWithHdr()?.buffer
    }

    /// Lock-free pull of the latest decoded `CVPixelBuffer` together with its
    /// HDR10 (`0x04` / 10-bit PQ) flag.
    package func takeLatestPictureFrameWithHdr() -> (buffer: CVPixelBuffer, isHdr10: Bool)? {
        guard let pcId = activePicturePcId,
              let client = mediaClients[pcId],
              let frame = client.frameMailbox.takeLatestFrame() else { return nil }
        let posted = client.frameMailbox.framesPosted
        if posted != lastPictureFrameCount {
            lastPictureFrameCount = posted
            lastPictureFrameTime = now()
            if !pictureHoldingScreenAwake {
                pictureHoldingScreenAwake = true
            }
        }
        return frame
    }

    /// Lock-free snapshot of the active (or specified) PC's 14-field D-95
    /// per-stage telemetry combining `ScreenTelemetrySeqlock` with cached host
    /// capabilities and stream metadata.
    package func telemetrySnapshot(for pcId: String? = nil) -> ScreenTelemetrySnapshot {
        let targetId = pcId ?? activePicturePcId ?? activeSoundPcId
        guard let targetId else { return ScreenTelemetrySnapshot() }
        let conn = wifi.get(targetId)
        let stream = snapshots[targetId]?.state?.stream
        let encoderName = stream?.telemetry?.encoderName ?? conn?.hostScreenCapabilities.encoderName
        if let client = mediaClients[targetId] {
            return client.telemetrySnapshot(encoderName: encoderName)
        }
        let meta = ScreenTelemetryMetadata(
            codec: stream?.video?.codec ?? stream?.telemetry?.codec ?? "",
            displayMode: stream?.video?.displayMode ?? stream?.telemetry?.displayMode
                ?? conn?.hostScreenCapabilities.strategyActive ?? "",
            strategyActive: stream?.telemetry?.strategyActive ?? conn?.hostScreenCapabilities.strategyActive ?? "",
            soundStrategyActive: stream?.audio?.soundStrategy ?? stream?.telemetry?.soundStrategyActive
                ?? conn?.hostSoundCapabilities.strategyActive ?? "",
            virtualRefreshHz: stream?.video?.virtualRefreshHz ?? 0,
            encoderName: encoderName,
            softwareEncoder: stream?.telemetry?.softwareEncoder ?? conn?.hostScreenCapabilities.softwareEncoder ?? false,
            streamHdr10: (stream?.video?.isHdr10 ?? false) || (stream?.telemetry?.hdr == "hdr10")
        )
        return ScreenTelemetrySnapshot(metadata: meta)
    }

    /// True if this device is currently holding sound ALONE on `pcId`
    /// (`audio.location == .selfDevice` and `video.placement != .selfDevice`).
    package func isHoldingSoundAlone(on pcId: String) -> Bool {
        guard let state = snapshots[pcId]?.state else { return false }
        return state.audio.location == .selfDevice && state.video.placement != .selfDevice
    }

    /// The single PC id (if any) whose 9876 + 9880 session must stay alive
    /// when Dish enters the background (D-91: sound alone continues; picture stops).
    package func backgroundKeptConnectionIds() -> Set<String> {
        if let soundPcId = activeSoundPcId, isHoldingSoundAlone(on: soundPcId) {
            return [soundPcId]
        }
        return []
    }

    /// Called when Dish enters the background.
    package func enteredBackground() -> Set<String> {
        cancelAllTargetPolling()
        clearAllPendingTiles()

        if let picturePcId = activePicturePcId {
            stopPictureForBackground(on: picturePcId)
        }

        let kept = backgroundKeptConnectionIds()
        for pcId in Array(mediaClients.keys) where !kept.contains(pcId) {
            teardownMediaClient(for: pcId)
        }
        if kept.isEmpty {
            nowPlayingPausedPcId = nil
            nowPlaying.clear()
        }
        return kept
    }

    /// Called when Dish returns to the foreground: refreshes `/api/screen` and
    /// Protocol 8 `/api/screen/streams` on every live session holding the screen grant.
    package func enteredForeground() {
        for (pcId, conn) in wifi.connections where conn.hasLiveSession && conn.screenGranted {
            scheduleRefresh(for: pcId)
            if wifi.speaksProtocol8(for: pcId) {
                Task { [weak self] in
                    _ = await self?.refreshStreamsRoster(for: pcId)
                }
            }
        }
    }

    // MARK: - Control-plane notifications from WifiConnectionManager

    package func handleGrantChanged(pcId: String, granted: Bool, denyReason _: String?) {
        _ = applySessionEvent(.grantChanged(granted: granted), for: pcId)
        if granted {
            refreshTasks[pcId]?.cancel()
            refreshTasks[pcId] = Task { [weak self] in
                await self?.refreshScreenState(for: pcId)
                guard !Task.isCancelled, let self else { return }
                // Detach from `refreshTasks` before fulfilling pending actions so
                // their own `performWrite` -> `bumpStateGeneration` never cancels
                // the fulfillment task itself.
                refreshTasks.removeValue(forKey: pcId)
                await fulfillPendingTileIfReady(for: pcId)
                await fulfillPendingSoundResumeIfReady(for: pcId)
            }
        } else {
            bumpStateGeneration(for: pcId)
            checkedStaleViewer.remove(pcId)
            clearPendingTile(for: pcId)
            updateSnapshot(for: pcId) { $0.state = nil }
            if pendingSoundResumePcId == pcId {
                pendingSoundResumePcId = nil
            }
            if lastPausedSoundPcId == pcId {
                lastPausedSoundPcId = nil
            }
            teardownMediaClient(for: pcId)
            if activePicturePcId == pcId {
                closeActivePicture(pcId: pcId)
            }
            if activeSoundPcId == pcId {
                activeSoundPcId = nil
            }
            if nowPlayingPausedPcId == pcId {
                nowPlayingPausedPcId = nil
            }
            syncNowPlaying()
        }
    }
}

package extension ScreenSessionManager {
    func handleEpochNoticed(pcId: String, epoch: UInt32) {
        let current = snapshots[pcId]?.state?.epoch ?? 0
        guard epoch == 0 || epoch != current else { return }
        scheduleRefresh(for: pcId)
    }

    func handleConnectionDropped(pcId: String, explicit: Bool = false) {
        _ = applySessionEvent(.connectionDropped, for: pcId)
        refreshTasks.removeValue(forKey: pcId)?.cancel()
        activeAudioRouteByPc.removeValue(forKey: pcId)
        activeAudioSourceByPc.removeValue(forKey: pcId)
        bumpStateGeneration(for: pcId)
        checkedStaleViewer.remove(pcId)
        clearPendingTile(for: pcId)
        cancelTargetPolling(for: pcId)
        cancelCloseWatch(for: pcId)
        teardownMediaClient(for: pcId)
        updateSnapshot(for: pcId) { $0.state = nil }
        if activePicturePcId == pcId {
            closeActivePicture(pcId: pcId)
        }
        if activeSoundPcId == pcId {
            activeSoundPcId = nil
        }
        if nowPlayingPausedPcId == pcId {
            nowPlayingPausedPcId = nil
        }
        if explicit {
            if lastPausedSoundPcId == pcId {
                lastPausedSoundPcId = nil
            }
            if pendingSoundResumePcId == pcId {
                pendingSoundResumePcId = nil
            }
        }
        syncNowPlaying()
    }

    internal func scheduleRefresh(for pcId: String) {
        refreshTasks[pcId]?.cancel()
        refreshTasks[pcId] = Task { [weak self] in
            await self?.refreshScreenState(for: pcId)
        }
    }
}
