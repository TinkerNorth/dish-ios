// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator owning live Satellite/Moonlight
/// picture & audio stream orchestration, unified `requestPlay` (`MS-IOS-05`),
/// independent local audio mute (`D-105`), per-session touch control modes,
/// and lock-free media/telemetry readouts.
@MainActor
package final class PlayScreenOrchestrator {
    let sessionControlModes = StateSource<[String: PlayControlMode]>(initial: [:])
    let localAudioMutedByPc = StateSource<[String: Bool]>(initial: [:])

    private let deps: PlaySurfaceDependencies
    private var readAttemptNotice: (@MainActor (String) -> ConnectionFailure?)?
    private var readPlatformFamily: (@MainActor () -> DishPlatformFamily)?
    private var onBind: (@MainActor (String, String) -> Void)?
    private var onClosePlay: (@MainActor () -> Void)?

    init(dependencies: PlaySurfaceDependencies) {
        deps = dependencies
    }

    func wire(
        readAttemptNotice: @escaping @MainActor (String) -> ConnectionFailure?,
        readPlatformFamily: @escaping @MainActor () -> DishPlatformFamily,
        onBind: @escaping @MainActor (String, String) -> Void,
        onClosePlay: @escaping @MainActor () -> Void
    ) {
        self.readAttemptNotice = readAttemptNotice
        self.readPlatformFamily = readPlatformFamily
        self.onBind = onBind
        self.onClosePlay = onClosePlay
    }

    var hasActivePictureStream: Bool {
        deps.screen.activePicturePcId != nil || deps.network.moonlight.activeVideoHostId != nil
    }

    var pictureHoldingScreenAwake: Bool {
        deps.screen.pictureHoldingScreenAwake || deps.network.moonlight.activeVideoHostId != nil
    }

    var homePlayCardsFacts: HomePlayCardsFacts {
        projector.homePlayCardsFacts
    }

    var activePictureFacts: ActivePictureFacts {
        projector.activePictureFacts
    }

    var playOverlayFacts: PlayOverlayFacts {
        projector.playOverlayFacts
    }

    func multiStreamFacts(for pcId: String) -> MultiStreamFacts {
        projector.multiStreamFacts(for: pcId)
    }

    func livePictureTelemetry(for pcId: String) -> ScreenStreamStats {
        if deps.network.moonlight.activeVideoHostId == pcId {
            return deps.network.moonlight.liveVideoStats()
        }
        return deps.screen.telemetry.stats(for: pcId)
    }

    func screenTelemetrySnapshot(for pcId: String? = nil) -> ScreenTelemetrySnapshot {
        let targetId = pcId ?? deps.streamSettings.activePictureStreamPcId
        if let targetId, targetId == deps.network.moonlight.activeVideoHostId {
            return deps.network.moonlight.activeVideoTelemetrySnapshot()
        }
        return deps.screen.telemetrySnapshot(for: targetId)
    }

    func activePictureFrameSource() -> PictureFrameSource? {
        deps.network.moonlight.activeVideoFrameSource ?? deps.screen.activePictureFrameSource
    }

    func activeVideoFormatBox(for pcId: String? = nil) -> VideoFormatDescriptionBox? {
        if deps.network.moonlight.activeVideoHostId != nil, pcId == nil || pcId == deps.network.moonlight.activeVideoHostId {
            return deps.network.moonlight.activeVideoFormatBox()
        }
        return deps.screen.activeVideoFormatBox(for: pcId)
    }

    func takeLatestDecodedPictureFrame() -> DecodedPictureFrame? {
        if deps.network.moonlight.activeVideoHostId != nil {
            return deps.network.moonlight.takeLatestDecodedVideoFrame()
        }
        return deps.screen.takeLatestDecodedPictureFrame()
    }

    func activePictureDisplaySignal(for pcId: String? = nil) -> (refreshHz: Int, isHdr10: Bool)? {
        if let mlHostId = deps.network.moonlight.activeVideoHostId, pcId == nil || pcId == mlHostId {
            return deps.network.moonlight.activeVideoDisplaySignal()
        }
        guard let targetId = pcId ?? deps.screen.activePicturePcId else { return nil }
        let snap = deps.screen.snapshot(for: targetId)
        let stats = deps.screen.telemetry.rawStats(for: targetId)
        let video = snap.state?.stream?.video
        let hz = video?.virtualRefreshHz ?? video?.fps ?? stats.fps
        let resolvedHz = hz > 0 ? hz : deps.screen.displayMetrics.maxFps
        return (refreshHz: resolvedHz, isHdr10: (video?.isHdr10 ?? false) || stats.hdr10)
    }

    func pressPlayAppTile(appId: String, on pcId: String, cardStaysInView: Bool) {
        if ConnectionHub.isMoonlight(pcId) {
            deps.network.moonlight.startVideoStream(hostId: pcId, appId: appId)
            return
        }
        Task { [weak self] in await self?.deps.screen.pressAppTile(appId: appId, on: pcId, cardStaysInView: cardStaysInView) }
    }

    func showScreenHere(on pcId: String) {
        if ConnectionHub.isMoonlight(pcId) {
            let apps = deps.network.moonlight.hostApps[pcId] ?? []
            let targetAppId = deps.network.moonlight.activeVideoAppId
                ?? apps.first(where: { $0.title.localizedCaseInsensitiveContains("desktop") })?.id
                ?? apps.first?.id
            if let targetAppId {
                deps.network.moonlight.startVideoStream(hostId: pcId, appId: targetAppId)
            }
            return
        }
        Task { [weak self] in await self?.deps.screen.showHere(on: pcId) }
    }

    @discardableResult
    func requestPlay(appId: String?, on pcId: String, cardStaysInView: Bool = false) -> PlayRequestOutcome {
        if deps.streamSettings.activePictureStreamPcId == pcId,
           appId == nil || deps.streamSettings.activePictureStreamAppId == appId
        {
            deps.screen.emitEvent(.openPictureSurface(pcId: pcId))
            return .returnedToStream
        }
        if needsMultiStreamJoinChoice(on: pcId) {
            refreshHostDisplays(for: pcId)
            refreshStreamsRoster(for: pcId)
            let ms = multiStreamFacts(for: pcId)
            let liveAppId = deps.screen.snapshot(for: pcId).state?.app?.id ?? ms.sessions.first?.appId
            if let appId, let liveAppId, appId == liveAppId, let attachId = ms.preferredAttachDisplayId {
                joinMultiStream(mode: .watchTogether(displayId: attachId), appId: nil, on: pcId)
                return .started
            }
            return .openJoinChoice(pcId: pcId, appId: appId)
        }
        if let appId {
            pressPlayAppTile(appId: appId, on: pcId, cardStaysInView: cardStaysInView)
        } else {
            showScreenHere(on: pcId)
        }
        return .started
    }

    func needsMultiStreamJoinChoice(on pcId: String) -> Bool {
        guard !ConnectionHub.isMoonlight(pcId),
              deps.network.wifi.speaksProtocol8(for: pcId),
              let state = deps.screen.snapshot(for: pcId).state,
              let meta = state.multiStream,
              meta.enabled else { return false }
        let selfAttached = state.video.placement == .selfDevice || deps.screen.activePicturePcId == pcId
        if (meta.otherActiveVideoStreams ?? 0) > 0 || state.video.placement == .otherDevice
            || state.roster.contains(where: { !$0.isSelf })
        {
            return true
        }
        if !selfAttached, state.displays.contains(where: { $0.attachCount > 0 }) {
            return true
        }
        return meta.sessions.contains { !$0.isOwn && $0.viewerCount > 0 }
    }

    func leavePlayCover() {
        deps.desktopInput.teardownForLeavePlayCover()
        if let mlHostId = deps.network.moonlight.activeVideoHostId {
            deps.streamSettings.clearLiveSessionOverrides(for: mlHostId)
            clearSessionControlModes(for: mlHostId)
            deps.playOverlay.resetForSessionEnd()
            deps.network.moonlight.stopVideoStream(hostId: mlHostId)
            return
        }
        if deps.screen.activePicturePcId != nil {
            closePicturePlay()
        } else {
            onClosePlay?()
        }
    }

    func closePicturePlay() {
        guard let pcId = deps.screen.activePicturePcId else { return }
        Task { [weak self] in await self?.deps.screen.closePictureSurface(on: pcId) }
    }

    func stopScreenStreaming(on pcId: String) {
        if ConnectionHub.isMoonlight(pcId) {
            deps.streamSettings.clearLiveSessionOverrides(for: pcId)
            deps.network.moonlight.stopVideoStream(hostId: pcId)
            return
        }
        Task { [weak self] in await self?.deps.screen.stopStreaming(on: pcId) }
    }

    func closeScreenApp(_ appId: String, on pcId: String) {
        if ConnectionHub.isMoonlight(pcId) {
            deps.streamSettings.clearLiveSessionOverrides(for: pcId)
            if let host = deps.network.moonlight.hostFor(pcId) {
                deps.network.moonlight.quitHostApp(host)
            }
            return
        }
        Task { [weak self] in await self?.deps.screen.closeApp(appId, on: pcId) }
    }

    func forceCloseScreenApp(_ appId: String, on pcId: String) {
        Task { [weak self] in await self?.deps.screen.forceCloseApp(appId, on: pcId) }
    }

    func closeActivePictureApp(_ appId: String) {
        guard let pcId = deps.streamSettings.activePictureStreamPcId else { return }
        deps.playOverlay.dismiss()
        closeScreenApp(appId, on: pcId)
    }

    func forceCloseActivePictureApp(_ appId: String) {
        guard let pcId = deps.streamSettings.activePictureStreamPcId else { return }
        deps.playOverlay.dismiss()
        if ConnectionHub.isMoonlight(pcId) {
            closeScreenApp(appId, on: pcId)
            return
        }
        forceCloseScreenApp(appId, on: pcId)
    }

    func switchActivePictureApp(_ appId: String) {
        if let mlHostId = deps.network.moonlight.activeVideoHostId {
            if appId != deps.network.moonlight.activeVideoAppId {
                deps.streamSettings.clearLiveSessionOverrides(for: mlHostId)
            }
            deps.network.moonlight.startVideoStream(hostId: mlHostId, appId: appId)
            return
        }
        guard let pcId = deps.screen.activePicturePcId else { return }
        pressPlayAppTile(appId: appId, on: pcId, cardStaysInView: false)
    }
}

extension PlayScreenOrchestrator {
    func isLocalAudioMuted(for pcId: String) -> Bool {
        if deps.network.moonlight.activeVideoHostId == pcId {
            return deps.network.moonlight.isLocalAudioMuted || (localAudioMutedByPc.state[pcId] ?? false)
        }
        return localAudioMutedByPc.state[pcId] ?? false
    }

    func setLocalAudioMuted(_ muted: Bool, for pcId: String) {
        localAudioMutedByPc.updateState { current in
            var copy = current
            copy[pcId] = muted
            return copy
        }
        if deps.network.moonlight.activeVideoHostId == pcId {
            deps.network.moonlight.setLocalAudioMuted(muted)
        } else {
            deps.screen.setLocalAudioMuted(muted, for: pcId)
        }
        deps.playOverlay.noteInteraction()
    }

    func audioStreamHealth(for pcId: String) -> AudioHealthMetrics {
        _ = livePictureTelemetry(for: pcId)
        if deps.network.moonlight.activeVideoHostId == pcId {
            return deps.network.moonlight.audioHealthSnapshot()
        }
        return deps.screen.audioPlayerHealth(for: pcId)
    }

    func togglePicturePlaySound() {
        deps.playOverlay.noteInteraction()
        if let mlHostId = deps.network.moonlight.activeVideoHostId {
            setLocalAudioMuted(!isLocalAudioMuted(for: mlHostId), for: mlHostId)
            return
        }
        guard let pcId = deps.screen.activePicturePcId else { return }
        if deps.screen.snapshot(for: pcId).state?.audio.location == .selfDevice {
            Task { [weak self] in await self?.deps.screen.setSoundOff(on: pcId) }
        } else {
            setLocalAudioMuted(false, for: pcId)
            Task { [weak self] in await self?.deps.screen.setSoundWithPicture(on: pcId) }
        }
    }

    func setAudioStreamRoute(_ choice: PlayAudioRouteChoice, for pcId: String) {
        deps.playOverlay.noteInteraction()
        guard !ConnectionHub.isMoonlight(pcId) else {
            setLocalAudioMuted(choice == .off, for: pcId)
            return
        }
        let isV8Active = deps.network.wifi.speaksProtocol8(for: pcId) && deps.screen.activeV8StreamId(for: pcId) != nil
        switch choice {
        case .withScreen, .bringHere:
            setLocalAudioMuted(false, for: pcId)
            if isV8Active {
                Task { [weak self] in _ = await self?.deps.screen.patchV8AudioRoute(.withStream, on: pcId) }
            } else {
                Task { [weak self] in await self?.deps.screen.setSoundWithPicture(on: pcId) }
            }
        case .both:
            setLocalAudioMuted(false, for: pcId)
            if isV8Active {
                Task { [weak self] in _ = await self?.deps.screen.patchV8AudioRoute(.both, on: pcId) }
            } else {
                Task { [weak self] in await self?.deps.screen.setSoundWithPicture(on: pcId) }
            }
        case .pcOnly, .off:
            let route: StreamAudioRouteV8 = choice == .pcOnly ? .pcOnly : .off
            if isV8Active {
                Task { [weak self] in _ = await self?.deps.screen.patchV8AudioRoute(route, on: pcId) }
            } else {
                Task { [weak self] in await self?.deps.screen.setSoundOff(on: pcId) }
            }
        }
    }

    func perform(_ intent: PlayScreenIntent, on pcId: String) {
        let screen = deps.screen
        switch intent {
        case let .setVideoTarget(target):
            Task { [weak screen] in await screen?.setVideoTarget(target, on: pcId) }
        case let .setSoundHere(enabled):
            Task { [weak screen] in await screen?.setSoundHere(enabled, on: pcId) }
        case .setSoundOff:
            Task { [weak screen] in await screen?.setSoundOff(on: pcId) }
        case .setSoundWithPicture:
            Task { [weak screen] in await screen?.setSoundWithPicture(on: pcId) }
        case .stopStreaming:
            stopScreenStreaming(on: pcId)
        case let .closeApp(appId):
            closeScreenApp(appId, on: pcId)
        case let .forceCloseApp(appId):
            forceCloseScreenApp(appId, on: pcId)
        case .startTargetsPolling:
            screen.startTargetPolling(for: pcId)
        case .stopTargetsPolling:
            screen.cancelTargetPolling(for: pcId)
        case let .setLocalAudioMuted(muted):
            setLocalAudioMuted(muted, for: pcId)
        case let .setAudioRoute(choice):
            setAudioStreamRoute(choice, for: pcId)
        case let .setAudioSource(source):
            deps.streamSettings.setAudioStreamSource(source, for: pcId)
        case let .setCastOverlayMode(mode):
            Task { [weak screen] in _ = await screen?.setCastOverlayMode(mode, on: pcId) }
        }
    }

    func perform(_ intent: MultiStreamIntent, on pcId: String) {
        let screen = deps.screen
        switch intent {
        case .clearMultiStreamConflict:
            screen.clearMultiStreamConflict(for: pcId)
        case let .joinMultiStream(mode, appId):
            joinMultiStream(mode: mode, appId: appId, on: pcId)
        case let .switchMultiStreamDisplay(displayId):
            deps.playOverlay.noteInteraction()
            Task { [weak screen] in _ = await screen?.switchMultiStreamDisplay(displayId, on: pcId) }
        case let .updateStreamInputPolicy(policy, streamId):
            deps.playOverlay.noteInteraction()
            Task { [weak screen] in _ = await screen?.updateStreamInputPolicy(policy, streamId: streamId, on: pcId) }
        case let .stopPeerStream(streamId):
            deps.playOverlay.noteInteraction()
            Task { [weak screen] in _ = await screen?.stopPeerStream(streamId, stopApp: false, on: pcId) }
        case let .setRosterPanicMute(muted):
            deps.playOverlay.noteInteraction()
            Task { [weak screen] in _ = await screen?.setRosterPanicMute(muted, on: pcId) }
        case .refreshHostDisplays:
            refreshHostDisplays(for: pcId)
        case .refreshStreamsRoster:
            refreshStreamsRoster(for: pcId)
        }
    }

    func joinMultiStream(mode: MultiStreamJoinMode, appId: String?, on pcId: String) {
        deps.screen.clearMultiStreamConflict(for: pcId)
        Task { [weak self] in _ = await self?.deps.screen.joinMultiStream(mode: mode, appId: appId, on: pcId) }
    }

    func refreshHostDisplays(for pcId: String) {
        Task { [weak self] in _ = await self?.deps.screen.refreshDisplays(for: pcId) }
    }

    func refreshStreamsRoster(for pcId: String) {
        Task { [weak self] in _ = await self?.deps.screen.refreshStreamsRoster(for: pcId) }
    }

    func resolvedPlayControlMode(for pcId: String, appId: String?, isDesktop: Bool) -> PlayControlMode {
        let appKey = "\(pcId)::\(appId ?? "default")"
        if let override = sessionControlModes.state[appKey] {
            return override
        }
        let plan = resolveInputOwnership(InputOwnershipFacts(
            platform: readPlatformFamily?() ?? .iPhone,
            isPlaySurfaceActive: true,
            isSceneActive: true,
            sessionMode: isDesktop ? .desktop : .game,
            hasPhysicalController: deps.pads.slots.contains(where: \.readable),
            hasOnScreenPadBound: deps.network.hub.bindings[onScreenSlotId] == pcId,
            rememberedTouchMode: deps.padArrange.rememberedControlMode(forAppKey: appKey)
        ))
        return plan.resolvedTouchControlMode
    }

    func rememberPlayControlMode(_ mode: PlayControlMode, for pcId: String, appId: String?) {
        let appKey = "\(pcId)::\(appId ?? "default")"
        var next = sessionControlModes.state
        next[appKey] = mode
        sessionControlModes.setState(next)
        deps.padArrange.setRememberedControlMode(mode, forAppKey: appKey)
        if mode.showsGamepad, deps.network.hub.bindings[onScreenSlotId] == nil {
            onBind?(onScreenSlotId, pcId)
        }
    }

    func activePlayControlMode(for picture: ActivePictureFacts) -> PlayControlMode? {
        guard let pcId = picture.pcId else { return nil }
        return resolvedPlayControlMode(for: pcId, appId: picture.appId, isDesktop: picture.appIsDesktop)
    }

    @discardableResult
    func hideGamepadOverlayForPhysicalController(for pcId: String, appId: String?, isDesktop: Bool) -> Bool {
        guard resolvedPlayControlMode(for: pcId, appId: appId, isDesktop: isDesktop).showsGamepad else { return false }
        let appKey = "\(pcId)::\(appId ?? "default")"
        var next = sessionControlModes.state
        next[appKey] = PlayControlMode.none
        sessionControlModes.setState(next)
        return true
    }

    func clearSessionControlModes(for pcId: String) {
        let prefix = "\(pcId)::"
        let filtered = sessionControlModes.state.filter { !$0.key.hasPrefix(prefix) }
        if filtered.count != sessionControlModes.state.count {
            sessionControlModes.setState(filtered)
        }
    }

    func updatePictureViewportTransform(zoom: Float, panX: Float, panY: Float) {
        if let source = activePictureFrameSource() {
            source.viewport.update(scale: zoom, panNdcX: panX, panNdcY: panY, wakeFrames: source.frames)
        }
    }

    func defaultPlayScreenForPicture(on pcId: String) -> PlayScreen {
        deps.network.hub.bindings[onScreenSlotId] == pcId ? .gamepad : .picture
    }

    private var projector: ScreenPlayFactsProjector {
        ScreenPlayFactsProjector(
            network: deps.network,
            screen: deps.screen,
            playOverlay: deps.playOverlay,
            streaming: deps.streaming,
            streamSettings: deps.streamSettings,
            library: deps.library,
            desktopInput: deps.desktopInput,
            isLocalAudioMuted: { [weak self] in self?.isLocalAudioMuted(for: $0) ?? false },
            readAttemptNotice: { [weak self] in self?.readAttemptNotice?($0) }
        )
    }
}
