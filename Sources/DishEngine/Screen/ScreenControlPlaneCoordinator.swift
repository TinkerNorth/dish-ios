// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Owns Protocol 6/7/8 control-plane read/write choreography (`GET`/`POST /api/screen`,
/// stale-viewer cleanup, two-stage `DELETE /api/screen/apps/{id}`, cross-PC exclusivity,
/// sound/video intent translation, and 404 Cast target recovery) so `ScreenSessionManager`
/// stays a razor-thin facade.
@MainActor
package final class ScreenControlPlaneCoordinator {
    private let restGateway: any ScreenRestGateway
    private let hostBridge: any ScreenHostBridge
    private let mediaHost: ScreenMediaLifecycleHost
    private let multiStream: ScreenMultiStreamCoordinator
    private let audioRoute: ScreenAudioRouteController
    private let castController: ScreenCastController
    private let closeWatch: ScreenAppCloseAndWatchCoordinator
    private var stateGenerationByPc: [String: UInt64] = [:]
    private var refreshTasksByPc: [String: Task<Void, Never>] = [:]
    private var checkedStaleViewer: Set<String> = []
    private var closingPicturePcIds: Set<String> = []

    package init(
        restGateway: any ScreenRestGateway,
        hostBridge: any ScreenHostBridge,
        mediaHost: ScreenMediaLifecycleHost,
        multiStream: ScreenMultiStreamCoordinator,
        audioRoute: ScreenAudioRouteController,
        castController: ScreenCastController,
        closeWatch: ScreenAppCloseAndWatchCoordinator
    ) {
        self.restGateway = restGateway
        self.hostBridge = hostBridge
        self.mediaHost = mediaHost
        self.multiStream = multiStream
        self.audioRoute = audioRoute
        self.castController = castController
        self.closeWatch = closeWatch
    }

    package func cleanStaleViewerIfNeeded(
        _ response: ScreenStateResponse,
        for pcId: String,
        acceptLanguage: String?,
        onApply: (ScreenStateResponse) -> Void
    ) async {
        guard !mediaHost.hasClient(for: pcId) else { return }
        let videoSelf = response.video.placement == .selfDevice
        let soundAloneSelf = response.audio.location == .selfDevice && !videoSelf
        guard videoSelf || soundAloneSelf else { return }
        let intent = ScreenDecisions.writeIntent(
            for: .cleanStaleViewer(videoSelf: videoSelf, soundAloneSelf: soundAloneSelf),
            video: response.video.placement,
            audioRoute: response.audio.parsedRoute,
            hasCurrentApp: response.app != nil
        )
        let cleaned = await restGateway.writeScreen(
            for: pcId,
            request: ScreenWriteRequest(intent: intent),
            acceptLanguage: acceptLanguage
        )
        if cleaned.httpStatus == 200 {
            onApply(cleaned)
        }
    }

    package func makePlayAppIntent(
        appId: String,
        on pcId: String,
        snapshot: PcScreenSnapshot
    ) -> (intent: ScreenWriteIntent, targetId: String?, targetName: String?) {
        let state = snapshot.state
        let placement = state?.video.placement ?? .none
        var intent = ScreenDecisions.writeIntent(
            for: .playTile(appId: appId),
            video: placement,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
        var targetId: String?
        var targetName: String?
        if placement == .none,
           let preferred = castController.preferredDestination(for: pcId),
           preferred.hasPrefix("cast:")
        {
            intent = ScreenWriteIntent(app: intent.app, video: preferred, audio: intent.audio)
            targetId = preferred
            targetName = snapshot.targets.targets.first(where: { $0.id == preferred })?.name
        }
        return (intent, targetId, targetName)
    }

    package func writeIntent(for act: ScreenAct, state: ScreenStateResponse?) -> ScreenWriteIntent {
        ScreenDecisions.writeIntent(
            for: act,
            video: state?.video.placement ?? .none,
            audioRoute: state?.audio.parsedRoute,
            hasCurrentApp: state?.app != nil
        )
    }

    package func stopStreamingIntent(state: ScreenStateResponse?) -> ScreenWriteIntent {
        let placement = state?.video.placement ?? .none
        let audioHere = state?.audio.location == .selfDevice
        let stopsPicture = placement != .none
        let stopsDeviceAudio = audioHere && state?.audio.parsedRoute == .device
        return ScreenWriteIntent(
            video: stopsPicture ? "none" : nil,
            audio: (stopsDeviceAudio || (!stopsPicture && audioHere)) ? "none" : nil
        )
    }

    package func performWrite(
        intent: ScreenWriteIntent,
        on pcId: String,
        snapshot: PcScreenSnapshot,
        displayMetrics: ScreenDisplayMetrics,
        acceptLanguage: String?,
        prepareClient: () -> ScreenMediaClient?
    ) async -> ScreenStateResponse {
        guard !intent.isEmpty else { return ScreenStateResponse() }
        let targetAppId = intent.app ?? snapshot.state?.app?.id
        let quick = hostBridge.resolvedSettings(for: pcId, appId: targetAppId)
        let alreadySelf = (snapshot.state?.video.placement == .selfDevice) || (snapshot.state?.audio.location == .selfDevice)
        let viewerInfo: (viewer: ScreenViewerDescription?, keepStreamId: UInt32?, preparedClient: ScreenMediaClient?) =
            if intent.needsViewer {
                mediaHost.prepareViewerDescription(
                    for: pcId,
                    alreadySelf: alreadySelf,
                    display: displayMetrics,
                    link: hostBridge.currentLinkKind,
                    quick: quick,
                    prepare: prepareClient
                )
            } else {
                (nil, nil, nil)
            }
        let request = ScreenWriteRequest(
            intent: intent,
            keep: viewerInfo.keepStreamId,
            viewer: viewerInfo.viewer,
            quickSettings: quick,
            displayWidth: displayMetrics.widthPx,
            displayHeight: displayMetrics.heightPx,
            includeAutoResets: viewerInfo.keepStreamId != nil
        )
        let response = await restGateway.writeScreen(for: pcId, request: request, acceptLanguage: acceptLanguage)
        if response.httpStatus == 200 {
            if let prepared = viewerInfo.preparedClient {
                mediaHost.installPreparedClient(prepared, for: pcId)
            }
        } else {
            viewerInfo.preparedClient?.stopAsync()
        }
        return response
    }

    package func classifyWriteError(
        _ response: ScreenStateResponse,
        for pcId: String,
        requestedTargetId: String?,
        requestedTargetName: String?,
        onRemoveTarget: (String) -> Void,
        onRefreshedTargets: @escaping @MainActor (ScreenTargetsResponse) -> Void
    ) -> ScreenUiEvent? {
        if response.error == ProtocolConstants.screenErrorNothingPlayable {
            return .nothingPlayable(pcId: pcId)
        }
        guard response.error == ProtocolConstants.screenErrorUnknownTarget || response.httpStatus == 404 else {
            return nil
        }
        let deadId = requestedTargetId ?? ""
        if !deadId.isEmpty {
            onRemoveTarget(deadId)
            castController.evictDeadTarget(deadId, for: pcId, onRefreshed: onRefreshedTargets)
        }
        return .castTargetGone(pcId: pcId, targetId: deadId, targetName: requestedTargetName)
    }
}

package extension ScreenControlPlaneCoordinator {

    func createMultiStream(
        mode: MultiStreamJoinMode,
        appId: String?,
        on pcId: String,
        displayMetrics: ScreenDisplayMetrics,
        acceptLanguage: String?,
        prepareClient: () -> ScreenMediaClient?,
        executor: any ScreenEffectExecuting
    ) async -> (succeeded: Bool, errorResponse: ScreenStateResponse?) {
        let quick = hostBridge.resolvedSettings(for: pcId, appId: appId)
        let spec = multiStream.displaySource(for: mode, quick: quick, displayMetrics: displayMetrics)
        let resolvedAppId: String? = if let override = spec.appIdOverride { override } else { appId }
        mediaHost.teardown(for: pcId)
        let prepared = prepareClient()
        let viewerDesc = prepared?.makeViewerDescription(
            display: displayMetrics,
            link: hostBridge.currentLinkKind,
            quickSettings: quick
        )
        let wireQuick = ScreenQuickSettingsWireDto(
            resolved: quick,
            displayWidth: displayMetrics.widthPx,
            displayHeight: displayMetrics.heightPx,
            includeAutoResets: false
        )
        let request = CreateStreamRequestDto(
            takeOver: spec.takeOver ? true : nil,
            app: resolvedAppId,
            displaySource: spec.source,
            audio: CreateStreamRequestDto.AudioBody(route: StreamAudioRouteV8.withStream.rawValue),
            viewer: viewerDesc,
            quickSettings: wireQuick
        )
        let ack = await restGateway.createScreenStream(for: pcId, request: request, acceptLanguage: acceptLanguage)
        guard ack.isSuccess else {
            prepared?.stopAsync()
            await multiStream.recordHttpError(ack, operation: .createStream, for: pcId, executor: executor)
            return (false, multiStream.makeErrorScreenResponse(from: ack))
        }
        if let prepared {
            mediaHost.installPreparedClient(prepared, for: pcId)
        }
        await multiStream.recordCreatedStream(ack: ack, for: pcId, executor: executor)
        return (true, nil)
    }

    func runCloseApp(
        _ appId: String,
        on pcId: String,
        force: Bool,
        acceptLanguage: String?,
        currentSnapshot: @escaping @MainActor () -> PcScreenSnapshot,
        updateSnapshot: @escaping @MainActor ((inout PcScreenSnapshot) -> Void) -> Void,
        applyServerState: (ScreenStateResponse) -> Void
    ) async {
        guard appId != ScreenDecisions.desktopAppId else { return }
        if force {
            closeWatch.cancelCloseWatch(for: pcId)
        }
        let initial = currentSnapshot()
        let appName = (force ? initial.stillRunningAppName : nil)
            ?? initial.state?.apps.first(where: { $0.id == appId })?.name
            ?? appId
        updateSnapshot { snap in
            if force || snap.stillRunningAppId == appId {
                snap.stillRunningAppId = nil
                snap.stillRunningAppName = nil
                snap.stillRunningNoticeUntil = nil
            }
            snap.closingAppIds.insert(appId)
        }
        let response = await restGateway.closeScreenApp(appId, on: pcId, force: force, acceptLanguage: acceptLanguage)
        guard response.httpStatus == 200 else {
            updateSnapshot { $0.closingAppIds.remove(appId) }
            return
        }
        applyServerState(response)
        let appDto = response.apps.first { $0.id == appId }
        guard appDto?.running == true else {
            updateSnapshot { $0.closingAppIds.remove(appId) }
            return
        }
        if !force, appDto?.isStillRunning == true {
            updateSnapshot { snap in
                snap.closingAppIds.remove(appId)
                snap.stillRunningAppId = appId
                snap.stillRunningAppName = appDto?.name.isEmpty == false ? appDto?.name : appName
            }
            return
        }
        armStillRunningWatch(
            appId: appId,
            appName: appName,
            on: pcId,
            currentSnapshot: currentSnapshot,
            updateSnapshot: updateSnapshot
        )
    }

    private func armStillRunningWatch(
        appId: String,
        appName: String,
        on pcId: String,
        currentSnapshot: @escaping @MainActor () -> PcScreenSnapshot,
        updateSnapshot: @escaping @MainActor ((inout PcScreenSnapshot) -> Void) -> Void
    ) {
        closeWatch.armCloseWatch(appId: appId, appName: appName, on: pcId) { [weak self] watchedId, watchedName, until in
            guard self != nil else { return }
            let latest = currentSnapshot().state?.apps.first { $0.id == watchedId }
            let stillOpen = latest?.running == true
            updateSnapshot { snap in
                snap.closingAppIds.remove(watchedId)
                if stillOpen {
                    snap.stillRunningAppId = watchedId
                    snap.stillRunningAppName = latest?.name.isEmpty == false ? latest?.name : watchedName
                    snap.stillRunningNoticeUntil = until
                }
            }
        }
    }

    func mergeServerStateIntoSnapshot(_ response: ScreenStateResponse, into snap: inout PcScreenSnapshot) {
        snap.state = response
        let stillClosing = Set(response.apps.filter(\.closing).map(\.id))
        snap.closingAppIds = snap.closingAppIds.intersection(stillClosing)
        if let stuckId = snap.stillRunningAppId,
           response.apps.first(where: { $0.id == stuckId })?.running != true
        {
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
            snap.stillRunningNoticeUntil = nil
        }
        if let timedOut = response.apps.first(where: { $0.running && $0.isStillRunning && $0.id != ScreenDecisions.desktopAppId }) {
            snap.stillRunningAppId = timedOut.id
            snap.stillRunningAppName = timedOut.name
        }
    }

    func releaseIntents(
        except pcId: String,
        activePicturePcId: String?,
        snapshotFor: (String) -> PcScreenSnapshot
    ) -> [(pcId: String, intent: ScreenWriteIntent)] {
        let otherPicturePc = activePicturePcId != pcId ? activePicturePcId : nil
        let otherSoundPc = audioRoute.activeSoundPcId != pcId ? audioRoute.activeSoundPcId : nil
        if let pausedPc = audioRoute.lastPausedPcId, pausedPc != pcId {
            audioRoute.clearPausedMarkers(for: pausedPc)
        }
        var intents: [(String, ScreenWriteIntent)] = []
        if let picPc = otherPicturePc {
            audioRoute.clearPausedMarkers(for: picPc)
            let stopDeviceAudio = otherSoundPc == picPc && snapshotFor(picPc).state?.audio.parsedRoute == .device
            intents.append((picPc, ScreenWriteIntent(video: "none", audio: stopDeviceAudio ? "none" : nil)))
        }
        if let soundPc = otherSoundPc, soundPc != otherPicturePc {
            audioRoute.clearPausedMarkers(for: soundPc)
            intents.append((soundPc, ScreenWriteIntent(audio: "none")))
        }
        return intents
    }

    func reconfigurePill(for fastPath: StreamReconfigureFastPath) -> PictureReconfigureStatus? {
        switch fastPath {
        case .none, .fastPath1: nil
        case .fastPath2: .applying
        case .fastPath3: .switching
        }
    }

    func bumpStateGeneration(for pcId: String) {
        refreshTasksByPc.removeValue(forKey: pcId)?.cancel()
        stateGenerationByPc[pcId] = (stateGenerationByPc[pcId] ?? 0) &+ 1
    }

    func stateGeneration(for pcId: String) -> UInt64 {
        stateGenerationByPc[pcId] ?? 0
    }

    func setRefreshTask(_ task: Task<Void, Never>?, for pcId: String) {
        refreshTasksByPc[pcId]?.cancel()
        refreshTasksByPc[pcId] = task
    }

    func detachRefreshTask(for pcId: String) {
        refreshTasksByPc.removeValue(forKey: pcId)
    }

    func markStaleViewerChecked(for pcId: String) -> Bool {
        checkedStaleViewer.insert(pcId).inserted
    }

    func clearStaleViewerChecked(for pcId: String) {
        checkedStaleViewer.remove(pcId)
    }

    func beginClosingPicture(for pcId: String) -> Bool {
        closingPicturePcIds.insert(pcId).inserted
    }

    func endClosingPicture(for pcId: String) {
        closingPicturePcIds.remove(pcId)
    }

    func videoTargetIntent(_ target: String, state: ScreenStateResponse?) -> ScreenWriteIntent {
        let act: ScreenAct = target == "none" ? .stopPicture : .showOnCast(targetId: target)
        return writeIntent(for: act, state: state)
    }

    func soundHereIntent(_ enabled: Bool, state: ScreenStateResponse?) -> ScreenWriteIntent {
        let placement = state?.video.placement ?? .none
        let act: ScreenAct = enabled ? .soundHereOn : (placement == .selfDevice ? .soundOff : .soundHereOff)
        return writeIntent(for: act, state: state)
    }

    func handleSoundHereOutcome(
        _ result: ScreenStateResponse,
        enabled: Bool,
        isActivePicture: Bool,
        on pcId: String,
        scheduleNotice: (WritableKeyPath<PcScreenSnapshot, Date?>) -> Void,
        emitEvent: (ScreenUiEvent) -> Void
    ) {
        guard result.httpStatus == 200 else { return }
        if !enabled, result.video.placement == .selfDevice {
            scheduleNotice(\.soundOffNoticeUntil)
        } else if enabled, result.audio.location != .selfDevice, result.app != nil {
            if isActivePicture {
                scheduleNotice(\.soundErrorNoticeUntil)
            } else {
                emitEvent(.soundFailed(pcId: pcId))
            }
        }
    }

    func applyPatchedAudioMedia(
        ack: MultiStreamActionResponseDto,
        requestedRoute: StreamAudioRouteV8,
        videoHere: Bool,
        for pcId: String,
        openStream: (ScreenStreamDto, Bool, Bool) -> Void
    ) {
        let confirmed = ack.streamEntry?.audioRoute ?? requestedRoute
        let wantsAudio = confirmed == .withStream || confirmed == .deviceOnly || confirmed == .both
        if let rotated = ack.toScreenStreamDto() {
            openStream(rotated, videoHere, wantsAudio)
        } else {
            let channels = ack.audioChannels ?? ack.streamEntry?.audioChannels ?? AudioRingBuffer.channels
            mediaHost.updateAudioChannels(for: pcId, channels: channels, audioEnabled: wantsAudio)
        }
    }
}
