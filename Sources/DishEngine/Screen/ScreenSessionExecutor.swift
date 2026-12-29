// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Callback bridge connecting `ScreenSessionExecutor` back to `ScreenSessionManager`'s
/// observable state without retaining a strong reference cycle.
@MainActor
protocol ScreenSessionStateOwner: AnyObject {
    var activePicturePcId: String? { get }
    var displayMetrics: ScreenDisplayMetrics { get }
    var currentAcceptLanguage: String? { get }
    func currentTime() -> Date
    func snapshot(for pcId: String) -> PcScreenSnapshot
    func updateSnapshot(for pcId: String, _ mutate: (inout PcScreenSnapshot) -> Void)
    func setActivePicturePc(_ pcId: String?)
    func emitEvent(_ event: ScreenUiEvent)
    func telemetrySnapshot(for pcId: String?) -> ScreenTelemetrySnapshot
    func applyIncomingStats(_ stats: ScreenStreamStats, for pcId: String)
    func refreshScreenState(for pcId: String) async -> ScreenStateResponse
    func pauseSoundFromSystem(on pcId: String, keepNowPlayingPaused: Bool) async
}

/// Executes 100% of `[ScreenSessionEffect]` outputs from `ScreenMultiStreamCoordinator`
/// and coordinates media-lane opening, server-state reconciliation, and background teardown.
@MainActor
package final class ScreenSessionExecutor: ScreenEffectExecuting, ScreenSyncEffectExecuting {
    private weak var owner: (any ScreenSessionStateOwner)?
    private let restGateway: any ScreenRestGateway
    private let hostBridge: any ScreenHostBridge
    private let mediaHost: ScreenMediaLifecycleHost
    private let multiStream: ScreenMultiStreamCoordinator
    private let audioRoute: ScreenAudioRouteController
    private let closeWatch: ScreenAppCloseAndWatchCoordinator
    private let controlPlane: ScreenControlPlaneCoordinator

    package init(
        restGateway: any ScreenRestGateway,
        hostBridge: any ScreenHostBridge,
        mediaHost: ScreenMediaLifecycleHost,
        multiStream: ScreenMultiStreamCoordinator,
        audioRoute: ScreenAudioRouteController,
        closeWatch: ScreenAppCloseAndWatchCoordinator,
        controlPlane: ScreenControlPlaneCoordinator
    ) {
        self.restGateway = restGateway
        self.hostBridge = hostBridge
        self.mediaHost = mediaHost
        self.multiStream = multiStream
        self.audioRoute = audioRoute
        self.closeWatch = closeWatch
        self.controlPlane = controlPlane
    }

    func attachOwner(_ owner: any ScreenSessionStateOwner) {
        self.owner = owner
    }

    // MARK: - ScreenEffectExecuting & ScreenSyncEffectExecuting

    @discardableResult
    package func openMediaLane(offer: ScreenStreamOfferInfo, for pcId: String) -> Bool {
        let stream = multiStream.takePendingCreatedOffer(for: pcId) ?? ScreenStreamDto(
            id: offer.numericStreamId,
            port: offer.port,
            salt: offer.salt,
            viewerTag: offer.viewerTag,
            aead: offer.aead
        )
        let audioEnabled = offer.audioChannels > 0
        let opened = mediaHost.openMediaLane(
            stream: stream,
            videoHere: true,
            audioEnabled: audioEnabled,
            for: pcId,
            prepare: { self.makeMediaClient(for: pcId) }
        )
        guard opened else {
            teardownMediaLane(for: pcId)
            multiStream.resetOwnershipAfterFailedOpen(for: pcId)
            owner?.updateSnapshot(for: pcId) { $0.pictureFailedNotice = true }
            owner?.emitEvent(.pictureFailed(pcId: pcId))
            return false
        }
        activatePictureIfNeeded(for: pcId)
        if audioEnabled {
            audioRoute.setActiveSound(pcId)
            audioRoute.syncNowPlaying()
        }
        startTelemetryWatchIfNeeded()
        closeWatch.telemetry.update(owner?.telemetrySnapshot(for: pcId) ?? ScreenTelemetrySnapshot())
        return true
    }

    package func openPlaySurface(for pcId: String) {
        guard let owner, owner.activePicturePcId == pcId, mediaHost.hasClient(for: pcId) else { return }
        owner.emitEvent(.openPictureSurface(pcId: pcId))
    }

    package func closePlaySurface(for pcId: String) {
        guard let owner, owner.activePicturePcId == pcId else { return }
        owner.setActivePicturePc(nil)
        closeWatch.stopStillPictureWatch(isAnyStreamActive: audioRoute.activeSoundPcId != nil)
        hostBridge.resetPlayOverlay()
        hostBridge.pictureSessionEnded(for: pcId)
        owner.emitEvent(.closePictureSurface(pcId: pcId))
    }

    package func autoBindControllers(for pcId: String) {
        let bound = hostBridge.autoBindUnboundControllers(to: pcId)
        if !bound.isEmpty {
            let pcName = restGateway.linkInfo(for: pcId).pcName
            owner?.emitEvent(.controllersAutoBound(pcId: pcId, pcName: pcName, slotIds: bound))
        }
    }

    package func teardownMediaLane(for pcId: String) {
        multiStream.removeActiveStream(for: pcId)
        mediaHost.teardown(for: pcId)
        audioRoute.clearActiveSoundIfMatching(pcId)
        audioRoute.syncNowPlaying()
        let stillActive = owner?.activePicturePcId != nil || audioRoute.activeSoundPcId != nil
        closeWatch.clearTelemetry(for: pcId, isAnyStreamActive: stillActive)
        owner?.updateSnapshot(for: pcId) { snap in
            snap.hasPicture = false
            snap.stalled = false
            snap.videoBlocked = false
        }
    }

    package func deleteV8Stream(streamId: String, stopApp: Bool, for pcId: String) async {
        _ = await restGateway.deleteScreenStream(
            for: pcId,
            streamId: streamId,
            stopApp: stopApp,
            acceptLanguage: owner?.currentAcceptLanguage
        )
        _ = await owner?.refreshScreenState(for: pcId)
    }

    package func patchV8StreamToSoundAlone(streamId: String, for pcId: String) async {
        _ = await restGateway.patchScreenStream(
            for: pcId,
            streamId: streamId,
            request: PatchStreamRequestDto(audioRoute: .deviceOnly),
            acceptLanguage: owner?.currentAcceptLanguage
        )
    }

    package func postLegacyStopVideo(keepSoundAlone: Bool, for pcId: String) async {
        let intent = ScreenWriteIntent(video: "none", audio: keepSoundAlone ? nil : "none")
        _ = await performWrite(intent: intent, on: pcId)
    }

    package func queueBackgroundDeleteV8Stream(streamId: String, stopApp _: Bool, for pcId: String) {
        restGateway.sendScreenStreamDeleteBeforeClose(
            for: pcId,
            streamId: streamId,
            acceptLanguage: owner?.currentAcceptLanguage
        )
    }

    package func queueBackgroundLegacyStopVideo(keepSoundAlone: Bool, for pcId: String) {
        restGateway.sendScreenStopBeforeClose(
            for: pcId,
            request: ScreenWriteRequest(video: "none", audio: keepSoundAlone ? nil : "none"),
            acceptLanguage: owner?.currentAcceptLanguage
        )
    }

    package func stopMoonlightStream(for _: String) {}

    package func revokeScreenGrant(for pcId: String) {
        restGateway.markScreenRevoked(for: pcId)
    }

    package func surfaceConflict(_ notice: MultiStreamConflictNotice, for pcId: String) {
        owner?.emitEvent(.multiStreamFailed(
            pcId: pcId,
            code: notice.code,
            fallbackDisplayId: notice.fallbackAttachDisplayId,
            maxVirtualDisplays: notice.maxVirtualDisplays
        ))
    }

    package func surfaceAdminStopped(for pcId: String) {
        audioRoute.clearActiveSoundIfMatching(pcId)
        let pcName = restGateway.linkInfo(for: pcId).pcName
        owner?.emitEvent(.soundEnded(pcId: pcId, pcName: pcName, reason: .adminStopped))
        audioRoute.syncNowPlaying()
    }
}

package extension ScreenSessionExecutor {
    func executePlayApp(appId: String, on pcId: String, cardStaysInView: Bool) async {
        guard let owner else { return }
        let snap = owner.snapshot(for: pcId)
        if snap.state?.video.placement == .selfDevice,
           snap.state?.app?.id == appId,
           owner.activePicturePcId == pcId,
           mediaHost.hasClient(for: pcId)
        {
            owner.emitEvent(.openPictureSurface(pcId: pcId))
            return
        }
        let plan = controlPlane.makePlayAppIntent(appId: appId, on: pcId, snapshot: snap)
        if plan.intent.video == "self" {
            await releaseOtherPcIfNeeded(except: pcId)
        }
        let result = await performWrite(intent: plan.intent, on: pcId, targetId: plan.targetId, targetName: plan.targetName)
        guard result.httpStatus == 200 else { return }
        if result.video.placement == .selfDevice {
            owner.emitEvent(.openPictureSurface(pcId: pcId))
            autoBindControllers(for: pcId)
        } else if cardStaysInView {
            autoBindControllers(for: pcId)
        }
    }

    func performWrite(
        intent: ScreenWriteIntent,
        on pcId: String,
        targetId: String? = nil,
        targetName: String? = nil
    ) async -> ScreenStateResponse {
        guard let owner, !intent.isEmpty else { return ScreenStateResponse() }
        controlPlane.bumpStateGeneration(for: pcId)
        let response = await controlPlane.performWrite(
            intent: intent,
            on: pcId,
            snapshot: owner.snapshot(for: pcId),
            displayMetrics: owner.displayMetrics,
            acceptLanguage: owner.currentAcceptLanguage,
            prepareClient: { self.makeMediaClient(for: pcId) }
        )
        if response.httpStatus == 200 {
            applyServerState(response, for: pcId)
        } else if let event = controlPlane.classifyWriteError(
            response,
            for: pcId,
            requestedTargetId: targetId,
            requestedTargetName: targetName,
            onRemoveTarget: { deadId in
                owner.updateSnapshot(for: pcId) { $0.targets.targets.removeAll { $0.id == deadId } }
            },
            onRefreshedTargets: { [weak owner] refreshed in
                owner?.updateSnapshot(for: pcId) { $0.targets = refreshed }
            }
        ) {
            owner.emitEvent(event)
        }
        return response
    }

    func releaseOtherPcIfNeeded(except pcId: String) async {
        guard let owner else { return }
        let intents = controlPlane.releaseIntents(
            except: pcId,
            activePicturePcId: owner.activePicturePcId,
            snapshotFor: { owner.snapshot(for: $0) }
        )
        for item in intents {
            _ = await performWrite(intent: item.intent, on: item.pcId)
        }
    }

    func applyServerState(_ response: ScreenStateResponse, for pcId: String) {
        guard let owner else { return }
        let previousEpoch = owner.snapshot(for: pcId).lastReportedEndedEpoch
        owner.updateSnapshot(for: pcId) { controlPlane.mergeServerStateIntoSnapshot(response, into: &$0) }
        multiStream.syncWithServerState(response, for: pcId, executor: self)
        syncMediaLane(response, for: pcId)
        if let ended = response.ended,
           ended.epoch != 0,
           ended.epoch != previousEpoch,
           ended.parsedWhat == .sound,
           hostBridge.isSceneActive
        {
            owner.updateSnapshot(for: pcId) { $0.lastReportedEndedEpoch = ended.epoch }
            owner.emitEvent(.soundEnded(pcId: pcId, pcName: restGateway.linkInfo(for: pcId).pcName, reason: ended.parsedReason))
        }
        audioRoute.syncNowPlaying()
    }

    @discardableResult
    func openStream(_ stream: ScreenStreamDto, videoHere: Bool, audioEnabled: Bool, for pcId: String) -> Bool {
        let opened = mediaHost.openMediaLane(
            stream: stream,
            videoHere: videoHere,
            audioEnabled: audioEnabled,
            for: pcId,
            prepare: { self.makeMediaClient(for: pcId) }
        )
        if opened {
            startTelemetryWatchIfNeeded()
        } else {
            teardownMediaLane(for: pcId)
        }
        return opened
    }

    func makeMediaClient(for pcId: String) -> ScreenMediaClient? {
        mediaHost.prepareClient(
            for: pcId,
            onStreamEnded: { [weak self] reason in self?.handleMediaStreamEnded(reason: reason, for: pcId) },
            onPullStats: { [weak self] in
                guard let self, let stats = mediaHost.takeLatestStats(for: pcId) else { return }
                owner?.applyIncomingStats(stats, for: pcId)
            },
            onPollScreenState: { [weak self] in self?.scheduleRefresh(for: pcId) },
            onDecoderFatalError: { [weak self] in await self?.handleDecoderFailure(for: pcId) },
            onAudioSystemStop: { [weak self] in await self?.owner?.pauseSoundFromSystem(on: pcId, keepNowPlayingPaused: false) }
        )
    }

    func stopPictureForBackground(on pcId: String) {
        guard let owner else { return }
        controlPlane.bumpStateGeneration(for: pcId)
        if restGateway.speaksProtocol8(for: pcId),
           let streamId = multiStream.activeV8StreamId(for: pcId, state: owner.snapshot(for: pcId).state)
        {
            multiStream.dispatchSync(.backgrounded, for: pcId, executor: self)
            if mediaHost.hasClient(for: pcId) {
                teardownMediaLane(for: pcId)
                closePlaySurface(for: pcId)
                queueBackgroundDeleteV8Stream(streamId: streamId, stopApp: false, for: pcId)
            }
            audioRoute.clearActiveSoundIfMatching(pcId)
            return
        }
        let stopDeviceAudio = owner.snapshot(for: pcId).state?.audio.location == .selfDevice
            && owner.snapshot(for: pcId).state?.audio.parsedRoute == .device
        closePlaySurface(for: pcId)
        teardownMediaLane(for: pcId)
        audioRoute.clearActiveSoundIfMatching(pcId)
        restGateway.sendScreenStopBeforeClose(
            for: pcId,
            request: ScreenWriteRequest(video: "none", audio: stopDeviceAudio ? "none" : nil),
            acceptLanguage: owner.currentAcceptLanguage
        )
    }

    func scheduleRefresh(for pcId: String) {
        guard let owner else { return }
        controlPlane.setRefreshTask(Task { [weak owner] in _ = await owner?.refreshScreenState(for: pcId) }, for: pcId)
    }

    func scheduleNotice(_ keyPath: WritableKeyPath<PcScreenSnapshot, Date?>, on pcId: String) {
        guard let owner else { return }
        let until = owner.currentTime().addingTimeInterval(ScreenAppCloseAndWatchCoordinator.transientNoticeSeconds)
        owner.updateSnapshot(for: pcId) { $0[keyPath: keyPath] = until }
        closeWatch.scheduleTransientBannerClear { [weak owner] now in
            guard let owner else { return }
            owner.updateSnapshot(for: pcId) { snap in
                if let exp = snap.soundErrorNoticeUntil, exp <= now {
                    snap.soundErrorNoticeUntil = nil
                }
                if let exp = snap.soundOffNoticeUntil, exp <= now {
                    snap.soundOffNoticeUntil = nil
                }
                if let exp = snap.stillRunningNoticeUntil, exp <= now {
                    snap.stillRunningNoticeUntil = nil
                }
            }
        }
    }

    func applyReconfigureOutcome(
        _ outcome: StreamSettingsReconfigurator.LiveReconfigureOutcome,
        for pcId: String
    ) async -> ScreenStateResponse {
        guard let owner else { return ScreenStateResponse() }
        switch outcome {
        case .ignored:
            return ScreenStateResponse()
        case let .v7Success(response):
            applyServerState(response, for: pcId)
            return response
        case let .v8Rotated(streamId, stream, channels):
            multiStream.recordRotatedV8StreamId(streamId, numericId: stream.id, for: pcId)
            openStream(
                stream,
                videoHere: owner.activePicturePcId == pcId,
                audioEnabled: (channels ?? 0) > 0 || audioRoute.activeSoundPcId == pcId,
                for: pcId
            )
            return await owner.refreshScreenState(for: pcId)
        case let .v8ChannelSwitch(channels):
            mediaHost.updateAudioChannels(for: pcId, channels: channels, audioEnabled: true)
            return await owner.refreshScreenState(for: pcId)
        case .v8SuccessNoMediaChange:
            return await owner.refreshScreenState(for: pcId)
        case let .failed(err):
            return err
        }
    }

    private func syncMediaLane(_ response: ScreenStateResponse, for pcId: String) {
        guard let owner else { return }
        let videoHere = response.video.placement == .selfDevice
        let audioHere = response.audio.location == .selfDevice
        let preserveV8 = !videoHere
            && response.stream == nil
            && multiStream.shouldPreserveV8MediaLane(response, hasClient: mediaHost.hasClient(for: pcId), for: pcId)
        if videoHere {
            activatePictureIfNeeded(for: pcId)
        } else if owner.activePicturePcId == pcId, !preserveV8 {
            closePlaySurface(for: pcId)
        }
        audioRoute.updateFromServerState(pcId: pcId, audioHere: audioHere, preserveV8: preserveV8)
        guard !preserveV8 else { return }
        guard videoHere || audioHere, let stream = response.stream else {
            teardownMediaLane(for: pcId)
            return
        }
        let ok = mediaHost.updateExistingOrOpen(
            stream: stream,
            videoHere: videoHere,
            audioEnabled: audioHere,
            for: pcId,
            prepare: { self.makeMediaClient(for: pcId) }
        )
        if ok {
            startTelemetryWatchIfNeeded()
        } else {
            teardownMediaLane(for: pcId)
            closePlaySurface(for: pcId)
        }
    }

    private func activatePictureIfNeeded(for pcId: String) {
        guard let owner, owner.activePicturePcId != pcId else { return }
        owner.setActivePicturePc(pcId)
        closeWatch.cancelBannerNoticeTask()
        hostBridge.resetPlayOverlay()
        closeWatch.startStillPictureWatch(
            activePictureFrames: { [weak self, weak owner] in
                guard let self, let activeId = owner?.activePicturePcId else { return nil }
                return mediaHost.framesPosted(for: activeId)
            },
            isStillActive: { [weak self, weak owner] in
                guard let self else { return false }
                return owner?.activePicturePcId != nil || audioRoute.activeSoundPcId != nil
            },
            telemetrySnapshotProvider: { [weak owner] in owner?.telemetrySnapshot(for: nil) ?? ScreenTelemetrySnapshot() }
        )
    }

    private func startTelemetryWatchIfNeeded() {
        closeWatch.startTelemetryTimerIfNeeded(
            isActive: { [weak self] in
                guard let self else { return false }
                return owner?.activePicturePcId != nil || audioRoute.activeSoundPcId != nil
            },
            snapshotProvider: { [weak self] in self?.owner?.telemetrySnapshot(for: nil) ?? ScreenTelemetrySnapshot() }
        )
    }

    private func handleDecoderFailure(for pcId: String) async {
        owner?.updateSnapshot(for: pcId) { $0.pictureFailedNotice = true }
        owner?.emitEvent(.pictureFailed(pcId: pcId))
        _ = await restGateway.writeScreen(
            for: pcId,
            request: ScreenWriteRequest(video: "none"),
            acceptLanguage: owner?.currentAcceptLanguage
        )
        teardownMediaLane(for: pcId)
    }

    private func handleMediaStreamEnded(reason: ScreenEndReason, for pcId: String) {
        let state = owner?.snapshot(for: pcId).state
        let numericId = mediaHost.activeStreamIds[pcId]
            ?? multiStream.activeV8StreamId(for: pcId, state: state).flatMap(UInt32.init)
            ?? 0
        multiStream.dispatchSync(.mediaStreamEnded(numericStreamId: numericId, reason: reason), for: pcId, executor: self)
        if reason == .adminStopped {
            if owner?.activePicturePcId == pcId || mediaHost.hasClient(for: pcId) {
                teardownMediaLane(for: pcId)
                closePlaySurface(for: pcId)
                surfaceAdminStopped(for: pcId)
            }
            return
        }
        scheduleRefresh(for: pcId)
    }
}
