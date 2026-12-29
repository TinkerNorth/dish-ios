// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Action entry points and lifecycle hooks for `ScreenSessionManager`,
/// delegating effect execution and media-lane choreography to `ScreenSessionExecutor`.
package extension ScreenSessionManager {

    func enteredBackground() -> Set<String> {
        castController.cancelAllTargetPolling()
        clearAllPendingTiles()
        if let picturePcId = activePicturePcId {
            executor.stopPictureForBackground(on: picturePcId)
        }
        let kept = backgroundKeptConnectionIds()
        for pcId in mediaHost.activeClientPcIds where !kept.contains(pcId) {
            executor.teardownMediaLane(for: pcId)
        }
        if kept.isEmpty {
            audioRoute.clearNowPlayingForBackground()
        }
        return kept
    }

    func enteredForeground() {
        for pcId in restGateway.connectedGrantedPcIds() {
            executor.scheduleRefresh(for: pcId)
            if restGateway.speaksProtocol8(for: pcId) {
                Task { [weak self] in _ = await self?.refreshStreamsRoster(for: pcId) }
            }
        }
    }

    func handleGrantChanged(pcId: String, granted: Bool, denyReason _: String?) {
        multiStream.dispatchSync(.grantChanged(granted: granted), for: pcId, executor: executor)
        if granted {
            let task = Task { [weak self] in
                await self?.refreshScreenState(for: pcId)
                guard !Task.isCancelled, let self else { return }
                controlPlane.detachRefreshTask(for: pcId)
                if let appId = snapshots[pcId]?.pendingAppId {
                    updateSnapshot(for: pcId) { $0.pendingAppId = nil }
                    await executor.executePlayApp(appId: appId, on: pcId, cardStaysInView: false)
                }
                if audioRoute.takePendingResume(matching: pcId) {
                    await setSoundHere(true, on: pcId)
                }
            }
            controlPlane.setRefreshTask(task, for: pcId)
            return
        }
        controlPlane.bumpStateGeneration(for: pcId)
        controlPlane.clearStaleViewerChecked(for: pcId)
        updateSnapshot(for: pcId) { snap in
            snap.pendingAppId = nil
            snap.state = nil
        }
        executor.teardownMediaLane(for: pcId)
        executor.closePlaySurface(for: pcId)
        audioRoute.clearForPc(pcId, clearPendingAndLast: true)
    }

    func handleEpochNoticed(pcId: String, epoch: UInt32) {
        let current = snapshots[pcId]?.state?.epoch ?? 0
        if epoch == 0 || epoch != current {
            executor.scheduleRefresh(for: pcId)
        }
    }

    func handleConnectionDropped(pcId: String, explicit: Bool = false) {
        multiStream.dispatchSync(.connectionDropped, for: pcId, executor: executor)
        controlPlane.bumpStateGeneration(for: pcId)
        controlPlane.clearStaleViewerChecked(for: pcId)
        castController.cancelTargetPolling(for: pcId)
        closeWatch.cancelCloseWatch(for: pcId)
        executor.teardownMediaLane(for: pcId)
        updateSnapshot(for: pcId) { snap in
            snap.pendingAppId = nil
            snap.state = nil
        }
        executor.closePlaySurface(for: pcId)
        audioRoute.clearForPc(pcId, clearPendingAndLast: explicit)
    }

    @discardableResult
    func refreshScreenState(for pcId: String) async -> ScreenStateResponse {
        let gen = controlPlane.stateGeneration(for: pcId)
        let rev = restGateway.linkInfo(for: pcId).sessionRevision
        let response = await restGateway.fetchScreen(for: pcId, acceptLanguage: currentAcceptLanguage)
        guard response.httpStatus == 200,
              controlPlane.stateGeneration(for: pcId) == gen,
              restGateway.linkInfo(for: pcId).sessionRevision == rev else { return response }
        let currentEpoch = snapshots[pcId]?.state?.epoch ?? 0
        if response.epoch > 0, currentEpoch > 0, response.epoch < currentEpoch {
            return response
        }
        executor.applyServerState(response, for: pcId)
        if controlPlane.markStaleViewerChecked(for: pcId) {
            await controlPlane.cleanStaleViewerIfNeeded(response, for: pcId, acceptLanguage: currentAcceptLanguage) {
                executor.applyServerState($0, for: pcId)
            }
        }
        return response
    }

    func pressAppTile(appId: String, on pcId: String, cardStaysInView: Bool) async {
        let link = restGateway.linkInfo(for: pcId)
        guard link.hasLiveSession, link.screenGranted else {
            updateSnapshot(for: pcId) { $0.pendingAppId = appId }
            restGateway.requestConnectIfKnown(pcId: pcId)
            return
        }
        await executor.executePlayApp(appId: appId, on: pcId, cardStaysInView: cardStaysInView)
    }

    func showHere(on pcId: String) async {
        let intent = controlPlane.writeIntent(for: .showHere, state: snapshots[pcId]?.state)
        await executor.releaseOtherPcIfNeeded(except: pcId)
        let result = await executor.performWrite(intent: intent, on: pcId)
        if result.httpStatus == 200, result.video.placement == .selfDevice {
            emitEvent(.openPictureSurface(pcId: pcId))
        }
    }

    func setVideoTarget(_ target: String, on pcId: String) async {
        if target == "self" {
            castController.setPreferredDestination("self", on: pcId)
            await showHere(on: pcId)
            return
        }
        let targetName = snapshots[pcId]?.targets.targets.first(where: { $0.id == target })?.name
        if target.hasPrefix("cast:") {
            castController.setPreferredDestination(target, on: pcId)
        }
        let intent = controlPlane.videoTargetIntent(target, state: snapshots[pcId]?.state)
        let result = await executor.performWrite(intent: intent, on: pcId, targetId: target, targetName: targetName)
        if result.httpStatus == 200, target.hasPrefix("cast:") {
            executor.autoBindControllers(for: pcId)
        }
    }

    func setSoundHere(_ enabled: Bool, on pcId: String) async {
        let state = snapshots[pcId]?.state
        if enabled {
            await executor.releaseOtherPcIfNeeded(except: pcId)
        } else {
            audioRoute.clearPausedMarkers(for: pcId)
        }
        let result = await executor.performWrite(intent: controlPlane.soundHereIntent(enabled, state: state), on: pcId)
        controlPlane.handleSoundHereOutcome(
            result,
            enabled: enabled,
            isActivePicture: activePicturePcId == pcId,
            on: pcId,
            scheduleNotice: { executor.scheduleNotice($0, on: pcId) },
            emitEvent: { emitEvent($0) }
        )
    }

    func pauseSoundFromSystem(on pcId: String, keepNowPlayingPaused: Bool) async {
        audioRoute.markSystemPause(pcId: pcId, keepNowPlayingPaused: keepNowPlayingPaused)
        let intent = controlPlane.writeIntent(for: .systemStoppedSound, state: snapshots[pcId]?.state)
        _ = await executor.performWrite(intent: intent, on: pcId)
    }

    func setSoundOff(on pcId: String) async {
        audioRoute.clearPausedMarkers(for: pcId)
        let intent = controlPlane.writeIntent(for: .soundOff, state: snapshots[pcId]?.state)
        let result = await executor.performWrite(intent: intent, on: pcId)
        if result.httpStatus == 200, result.video.placement == .selfDevice {
            executor.scheduleNotice(\.soundOffNoticeUntil, on: pcId)
        }
    }

    func setSoundWithPicture(on pcId: String) async {
        audioRoute.clearPausedMarkers(for: pcId)
        let intent = controlPlane.writeIntent(for: .soundWithScreen, state: snapshots[pcId]?.state)
        _ = await executor.performWrite(intent: intent, on: pcId)
    }

    func stopStreaming(on pcId: String) async {
        audioRoute.clearPausedMarkers(for: pcId)
        let intent = controlPlane.stopStreamingIntent(state: snapshots[pcId]?.state)
        if !intent.isEmpty {
            _ = await executor.performWrite(intent: intent, on: pcId)
        }
    }

    func closePictureSurface(on pcId: String) async {
        guard snapshots[pcId]?.state?.video.placement == .selfDevice || activePicturePcId == pcId,
              controlPlane.beginClosingPicture(for: pcId) else { return }
        defer { controlPlane.endClosingPicture(for: pcId) }
        if restGateway.speaksProtocol8(for: pcId), let streamId = activeV8StreamId(for: pcId) {
            await multiStream.dispatch(.leaveRequested(keepSoundAlone: false), for: pcId, executor: executor)
            if mediaHost.hasClient(for: pcId) {
                await executor.deleteV8Stream(streamId: streamId, stopApp: false, for: pcId)
                executor.teardownMediaLane(for: pcId)
                executor.closePlaySurface(for: pcId)
            }
            return
        }
        _ = await executor.performWrite(intent: ScreenWriteIntent(video: "none"), on: pcId)
    }

    func closeApp(_ appId: String, on pcId: String) async {
        await runClose(appId, on: pcId, force: false)
    }

    func forceCloseApp(_ appId: String, on pcId: String) async {
        await runClose(appId, on: pcId, force: true)
    }

    private func runClose(_ appId: String, on pcId: String, force: Bool) async {
        controlPlane.bumpStateGeneration(for: pcId)
        await controlPlane.runCloseApp(
            appId,
            on: pcId,
            force: force,
            acceptLanguage: currentAcceptLanguage,
            currentSnapshot: { [weak self] in self?.snapshot(for: pcId) ?? PcScreenSnapshot() },
            updateSnapshot: { [weak self] mutate in self?.updateSnapshot(for: pcId, mutate) },
            applyServerState: { executor.applyServerState($0, for: pcId) }
        )
    }

    func resumeSoundFromNowPlaying(on pcId: String) async {
        let link = restGateway.linkInfo(for: pcId)
        if link.hasLiveSession, link.screenGranted {
            audioRoute.setPendingResume(for: nil)
            await setSoundHere(true, on: pcId)
            return
        }
        audioRoute.setPendingResume(for: pcId)
        restGateway.requestConnectIfKnown(pcId: pcId)
    }

    @discardableResult
    func joinMultiStream(mode: MultiStreamJoinMode, appId: String?, on pcId: String) async -> ScreenStateResponse {
        if case .takeOver = mode, !restGateway.speaksProtocol8(for: pcId) {
            if let appId {
                await pressAppTile(appId: appId, on: pcId, cardStaysInView: false)
            } else {
                await showHere(on: pcId)
            }
            return snapshots[pcId]?.state ?? ScreenStateResponse()
        }
        controlPlane.bumpStateGeneration(for: pcId)
        let result = await controlPlane.createMultiStream(
            mode: mode,
            appId: appId,
            on: pcId,
            displayMetrics: displayMetrics,
            acceptLanguage: currentAcceptLanguage,
            prepareClient: { executor.makeMediaClient(for: pcId) },
            executor: executor
        )
        guard result.succeeded else { return result.errorResponse ?? ScreenStateResponse() }
        return await refreshScreenState(for: pcId)
    }

    @discardableResult
    func switchMultiStreamDisplay(_ displayId: String, on pcId: String) async -> ScreenStateResponse {
        guard restGateway.speaksProtocol8(for: pcId),
              let streamId = snapshots[pcId]?.state?.myStreamId else { return ScreenStateResponse() }
        return await runV8Mutation(for: pcId) {
            await restGateway.patchScreenStream(
                for: pcId,
                streamId: streamId,
                request: PatchStreamRequestDto(displayId: displayId),
                acceptLanguage: currentAcceptLanguage
            )
        }
    }

    @discardableResult
    func updateStreamInputPolicy(_ policy: StreamInputPolicyDto, streamId: String, on pcId: String) async -> ScreenStateResponse {
        await runV8Mutation(for: pcId) {
            await restGateway.updateStreamInputPolicy(for: pcId, streamId: streamId, policy: policy)
        }
    }

    @discardableResult
    func stopPeerStream(_ streamId: String, stopApp: Bool = false, on pcId: String) async -> ScreenStateResponse {
        await runV8Mutation(for: pcId) {
            let ack = await restGateway.deleteScreenStream(
                for: pcId,
                streamId: streamId,
                stopApp: stopApp,
                acceptLanguage: currentAcceptLanguage
            )
            if ack.isSuccess {
                await multiStream.dispatch(.httpDeleteSucceeded(streamId: streamId), for: pcId, executor: executor)
            }
            return ack
        }
    }

    @discardableResult
    func setRosterPanicMute(_ muted: Bool, on pcId: String) async -> ScreenStateResponse {
        await runV8Mutation(for: pcId) {
            await restGateway.setRosterPanicMute(for: pcId, muted: muted)
        }
    }

    private func runV8Mutation(
        for pcId: String,
        action: () async -> MultiStreamActionResponseDto
    ) async -> ScreenStateResponse {
        guard restGateway.speaksProtocol8(for: pcId) else { return ScreenStateResponse() }
        controlPlane.bumpStateGeneration(for: pcId)
        let ack = await action()
        return ack.isSuccess ? await refreshScreenState(for: pcId) : multiStream.makeErrorScreenResponse(from: ack)
    }

    @discardableResult
    func refreshDisplays(for pcId: String) async -> ScreenDisplaysResponseDto {
        let response = await restGateway.fetchScreenDisplays(for: pcId)
        if response.httpStatus == 200 {
            updateSnapshot(for: pcId) { multiStream.mergeDisplays(response, into: &$0) }
            await multiStream.recordDisplaysRefreshed(response, for: pcId, executor: executor)
        }
        return response
    }

    @discardableResult
    func refreshStreamsRoster(for pcId: String) async -> ScreenStreamsRosterResponseDto {
        guard restGateway.speaksProtocol8(for: pcId) else { return ScreenStreamsRosterResponseDto() }
        let response = await restGateway.fetchScreenStreams(for: pcId)
        if response.httpStatus == 200 {
            updateSnapshot(for: pcId) { multiStream.mergeStreamsRoster(response, for: pcId, into: &$0) }
        }
        return response
    }

    @discardableResult
    func patchV8AudioRoute(_ route: StreamAudioRouteV8, soundStrategy: String? = nil, on pcId: String) async -> ScreenStateResponse {
        guard let streamId = activeV8StreamId(for: pcId) else { return ScreenStateResponse() }
        return await runV8Mutation(for: pcId) {
            let ack = await multiStream.patchAudioRoute(
                route,
                soundStrategy: soundStrategy,
                streamId: streamId,
                acceptLanguage: currentAcceptLanguage,
                on: pcId,
                executor: executor
            )
            if ack.isSuccess {
                controlPlane.applyPatchedAudioMedia(ack: ack, requestedRoute: route, videoHere: activePicturePcId == pcId, for: pcId) {
                    executor.openStream($0, videoHere: $1, audioEnabled: $2, for: pcId)
                }
            }
            return ack
        }
    }

    @discardableResult
    func patchV8AudioSource(_ source: ScreenAudioSourceV8, on pcId: String) async -> ScreenStateResponse {
        guard let streamId = activeV8StreamId(for: pcId) else { return ScreenStateResponse() }
        return await runV8Mutation(for: pcId) {
            await multiStream.patchAudioSource(source, streamId: streamId, acceptLanguage: currentAcceptLanguage, on: pcId)
        }
    }

    @discardableResult
    func applyLiveQuickSettings(
        _ resolved: StreamQuickSettings,
        fastPath: StreamReconfigureFastPath,
        on pcId: String
    ) async -> ScreenStateResponse {
        let pill = controlPlane.reconfigurePill(for: fastPath)
        if let pill {
            updateSnapshot(for: pcId) { $0.reconfiguringStatus = pill }
        }
        defer {
            if pill != nil {
                updateSnapshot(for: pcId) { $0.reconfiguringStatus = nil }
            }
        }
        controlPlane.bumpStateGeneration(for: pcId)
        let context = StreamSettingsReconfigurator.ReconfigureContext(
            state: snapshots[pcId]?.state,
            v8StreamId: activeV8StreamId(for: pcId),
            legacyStreamId: mediaHost.activeStreamIds[pcId],
            hasMediaClient: mediaHost.hasClient(for: pcId),
            displayMetrics: displayMetrics,
            acceptLanguage: currentAcceptLanguage
        )
        let outcome = await reconfigurator.applyLiveQuickSettings(resolved, fastPath: fastPath, on: pcId, context: context)
        return await executor.applyReconfigureOutcome(outcome, for: pcId)
    }

    @discardableResult
    func refreshLibrary(for pcId: String, force: Bool = false) async -> ScreenLibraryResponse {
        updateSnapshot(for: pcId) { $0.scanningLibrary = true }
        defer { updateSnapshot(for: pcId) { $0.scanningLibrary = false } }
        let response = await reconfigurator.refreshLibrary(for: pcId, force: force, acceptLanguage: currentAcceptLanguage)
        if !response.notModified, response.httpStatus == 200 {
            updateSnapshot(for: pcId) { $0.libraryApps = response.apps }
        }
        return response
    }

    @discardableResult
    func setCastOverlayMode(_ mode: CastOverlayMode, on pcId: String) async -> Bool {
        await castController.setCastOverlayMode(mode, on: pcId)
    }
}
