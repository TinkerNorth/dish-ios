// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Decision returned by unified `AppModel.requestPlay(appId:on:)` (`MS-IOS-05`).
package enum PlayRequestOutcome: Equatable, Sendable {
    case started
    case returnedToStream
    case openJoinChoice(pcId: String, appId: String?)
}

/// Live audio stream routing, independent client-side mute, Moonlight Home Play
/// card synthesis, Protocol 8 multi-stream, and Chromecast companion intents.
package extension AppModel {

    // MARK: - Form Factor & Screen / Sound Intents

    func updateClientFormFactor(isTablet: Bool) {
        #if os(tvOS)
        platformFamily = .tvOS
        network.wifi.setClientFormFactor("tv")
        #else
        platformFamily = isTablet ? .iPad : .iPhone
        network.wifi.setClientFormFactor(isTablet ? "tablet" : "phone")
        #endif
    }

    func setScreenVideoTarget(_ target: String, on pcId: String) {
        Task { [weak self] in
            await self?.screen.setVideoTarget(target, on: pcId)
        }
    }

    func setPreferredPlayDestination(_ target: String, on pcId: String) {
        screen.setPreferredDestination(target, on: pcId)
    }

    func setScreenSoundHere(_ enabled: Bool, on pcId: String) {
        Task { [weak self] in
            await self?.screen.setSoundHere(enabled, on: pcId)
        }
    }

    func setScreenSoundOff(on pcId: String) {
        Task { [weak self] in
            await self?.screen.setSoundOff(on: pcId)
        }
    }

    func setScreenSoundWithPicture(on pcId: String) {
        Task { [weak self] in
            await self?.screen.setSoundWithPicture(on: pcId)
        }
    }

    func togglePicturePlaySound() {
        screen.notePictureOverlayInteraction()
        if let mlHostId = network.moonlight.activeVideoHostId {
            setLocalAudioMuted(!isLocalAudioMuted(for: mlHostId), for: mlHostId)
            return
        }
        guard let pcId = screen.activePicturePcId else { return }
        let audioHere = screen.snapshot(for: pcId).state?.audio.location == .selfDevice
        if audioHere {
            setScreenSoundOff(on: pcId)
        } else {
            setLocalAudioMuted(false, for: pcId)
            setScreenSoundWithPicture(on: pcId)
        }
    }

    func stopScreenStreaming(on pcId: String) {
        if ConnectionHub.isMoonlight(pcId) {
            clearLiveSessionOverrides(for: pcId)
            network.moonlight.stopVideoStream(hostId: pcId)
            return
        }
        Task { [weak self] in
            await self?.screen.stopStreaming(on: pcId)
        }
    }

    func closeScreenApp(_ appId: String, on pcId: String) {
        if ConnectionHub.isMoonlight(pcId) {
            clearLiveSessionOverrides(for: pcId)
            if let host = network.moonlight.hostFor(pcId) {
                network.moonlight.quitHostApp(host)
            }
            return
        }
        Task { [weak self] in
            await self?.screen.closeApp(appId, on: pcId)
        }
    }

    func forceCloseScreenApp(_ appId: String, on pcId: String) {
        Task { [weak self] in
            await self?.screen.forceCloseApp(appId, on: pcId)
        }
    }

    func closePicturePlay() {
        guard let pcId = screen.activePicturePcId else { return }
        Task { [weak self] in
            await self?.screen.closePictureSurface(on: pcId)
        }
    }

    func startScreenTargetsPolling(for pcId: String) {
        screen.startTargetPolling(for: pcId)
    }

    func stopScreenTargetsPolling(for pcId: String) {
        screen.cancelTargetPolling(for: pcId)
    }

    // MARK: - Live Audio Stream & Independent Local Mute (`D-105`)

    func isLocalAudioMuted(for pcId: String) -> Bool {
        if network.moonlight.activeVideoHostId == pcId {
            return network.moonlight.isLocalAudioMuted || (localAudioMutedByPc.state[pcId] ?? false)
        }
        return localAudioMutedByPc.state[pcId] ?? false
    }

    func setLocalAudioMuted(_ muted: Bool, for pcId: String) {
        localAudioMutedByPc.updateState { current in
            var copy = current
            copy[pcId] = muted
            return copy
        }
        if network.moonlight.activeVideoHostId == pcId {
            network.moonlight.setLocalAudioMuted(muted)
        } else {
            screen.setLocalAudioMuted(muted, for: pcId)
        }
        screen.notePictureOverlayInteraction()
    }

    func audioStreamHealth(for pcId: String) -> AudioHealthMetrics {
        _ = livePictureTelemetry(for: pcId)
        if network.moonlight.activeVideoHostId == pcId {
            return network.moonlight.audioHealthSnapshot()
        }
        return screen.audioPlayerHealth(for: pcId)
    }

    func setAudioStreamRoute(_ choice: PlayAudioRouteChoice, for pcId: String) {
        screen.notePictureOverlayInteraction()
        guard !ConnectionHub.isMoonlight(pcId) else {
            setLocalAudioMuted(choice == .off, for: pcId)
            return
        }
        let isV8Active = network.wifi.speaksProtocol8(for: pcId) && screen.activeV8StreamId(for: pcId) != nil
        switch choice {
        case .withScreen, .bringHere:
            setLocalAudioMuted(false, for: pcId)
            if isV8Active {
                Task { [weak self] in _ = await self?.screen.patchV8AudioRoute(.withStream, on: pcId) }
            } else {
                setScreenSoundWithPicture(on: pcId)
            }
        case .both:
            setLocalAudioMuted(false, for: pcId)
            if isV8Active {
                Task { [weak self] in _ = await self?.screen.patchV8AudioRoute(.both, on: pcId) }
            } else {
                setScreenSoundWithPicture(on: pcId)
            }
        case .pcOnly, .off:
            let route: StreamAudioRouteV8 = choice == .pcOnly ? .pcOnly : .off
            if isV8Active {
                Task { [weak self] in _ = await self?.screen.patchV8AudioRoute(route, on: pcId) }
            } else {
                setScreenSoundOff(on: pcId)
            }
        }
    }

    // MARK: - Protocol 8 Multi-Stream & Chromecast Companion (`D-106`, `D-107`)

    func clearMultiStreamConflict(for pcId: String) {
        screen.clearMultiStreamConflict(for: pcId)
    }

    func joinMultiStream(mode: MultiStreamJoinMode, appId: String?, on pcId: String) {
        screen.clearMultiStreamConflict(for: pcId)
        Task { [weak self] in
            _ = await self?.screen.joinMultiStream(mode: mode, appId: appId, on: pcId)
        }
    }

    func switchMultiStreamDisplay(_ displayId: String, on pcId: String) {
        screen.notePictureOverlayInteraction()
        Task { [weak self] in
            _ = await self?.screen.switchMultiStreamDisplay(displayId, on: pcId)
        }
    }

    func updateStreamInputPolicy(_ policy: StreamInputPolicyDto, streamId: String, on pcId: String) {
        screen.notePictureOverlayInteraction()
        Task { [weak self] in
            _ = await self?.screen.updateStreamInputPolicy(policy, streamId: streamId, on: pcId)
        }
    }

    func stopPeerStream(_ streamId: String, on pcId: String) {
        screen.notePictureOverlayInteraction()
        Task { [weak self] in
            _ = await self?.screen.stopPeerStream(streamId, stopApp: false, on: pcId)
        }
    }

    func setRosterPanicMute(_ muted: Bool, on pcId: String) {
        screen.notePictureOverlayInteraction()
        Task { [weak self] in
            _ = await self?.screen.setRosterPanicMute(muted, on: pcId)
        }
    }

    func refreshHostDisplays(for pcId: String) {
        Task { [weak self] in
            _ = await self?.screen.refreshDisplays(for: pcId)
        }
    }

    func refreshStreamsRoster(for pcId: String) {
        Task { [weak self] in
            _ = await self?.screen.refreshStreamsRoster(for: pcId)
        }
    }

    func setCastOverlayMode(_ mode: CastOverlayMode, on pcId: String) {
        Task { [weak self] in
            _ = await self?.screen.setCastOverlayMode(mode, on: pcId)
        }
    }

    /// True when `pcId` has an active stream owned by another viewer on a v8 host,
    /// including Guest-scoped responses where `roster` is empty (`MS-IOS-03`).
    func needsMultiStreamJoinChoice(on pcId: String) -> Bool {
        guard !ConnectionHub.isMoonlight(pcId),
              network.wifi.speaksProtocol8(for: pcId),
              let state = screen.snapshot(for: pcId).state,
              let meta = state.multiStream,
              meta.enabled else { return false }
        let selfAttached = state.video.placement == .selfDevice || screen.activePicturePcId == pcId
        if (meta.otherActiveVideoStreams ?? 0) > 0 {
            return true
        }
        if state.video.placement == .otherDevice || state.roster.contains(where: { !$0.isSelf }) {
            return true
        }
        if !selfAttached, state.displays.contains(where: { $0.attachCount > 0 }) {
            return true
        }
        return meta.sessions.contains { !$0.isOwn && $0.viewerCount > 0 }
    }

    /// Unified Play entrypoint across ALL iOS & tvOS surfaces (`MS-IOS-05`):
    /// returns to self stream if already active, 1-tap joins when tapping the
    /// already-live app on a v8 host, opens Join Choice UI when another app or
    /// screen option is needed, or launches directly when idle.
    @discardableResult
    func requestPlay(appId: String?, on pcId: String, cardStaysInView: Bool = false) -> PlayRequestOutcome {
        if activePictureStreamPcId == pcId, appId == nil || activePictureStreamAppId == appId {
            screen.emitEvent(.openPictureSurface(pcId: pcId))
            return .returnedToStream
        }
        if needsMultiStreamJoinChoice(on: pcId) {
            refreshHostDisplays(for: pcId)
            refreshStreamsRoster(for: pcId)
            let ms = multiStreamFacts(for: pcId)
            let state = screen.snapshot(for: pcId).state
            let liveAppId = state?.app?.id ?? ms.sessions.first?.appId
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

    // MARK: - Fact Builders

    internal func buildMoonlightPcScreenFact(for row: ConnectionSummary) -> PcScreenFact? {
        guard network.moonlight.store.host(id: row.id)?.paired == true else { return nil }
        let apps = moonlightLibraryApps(for: row.id)
        let isActive = network.moonlight.activeVideoHostId == row.id
        var syntheticState = ScreenStateResponse()
        syntheticState.apps = apps
        if isActive, let activeAppId = network.moonlight.activeVideoAppId {
            syntheticState.app = ScreenCurrentAppDto(id: activeAppId, state: "running")
            syntheticState.video = ScreenVideoLocationDto(on: "self")
            let audioOn = isLocalAudioMuted(for: row.id) ? "none" : "self"
            syntheticState.audio = ScreenAudioLocationDto(on: audioOn, route: "picture")
        }
        return PcScreenFact(
            id: row.id,
            pcName: row.name,
            isSatellite: false,
            speaksProtocol8: false,
            linkState: row.live,
            notice: attemptNotice(attemptNotices.state[row.id], live: row.live),
            protocolCompat: .current,
            showsPlayCard: true,
            screenCapabilityPresent: true,
            screenSupported: true,
            soundSupported: true,
            screenGranted: true,
            libraryApps: apps,
            state: syntheticState,
            stats: isActive ? network.moonlight.liveVideoStats() : ScreenStreamStats()
        )
    }

    internal func buildSatelliteAudioStreamFacts(for pcId: String, fact: PcScreenFact?) -> AudioStreamFacts {
        let streamAudio = fact?.state?.stream?.audio
        let selfRoster = fact?.state?.roster.first(where: \.isSelf)
        let audioLoc = fact?.state?.audio.location ?? .none
        let health = screen.audioPlayerHealth(for: pcId)
        let castTarget: String? = if case let .cast(_, name, _) = fact?.state?.video.placement {
            name
        } else {
            nil
        }
        let routeV8 = screen.activeAudioRouteByPc[pcId] ?? selfRoster?.audioRoute
        let sourceV8 = screen.activeAudioSourceByPc[pcId] ?? selfRoster?.audioSource
        return AudioStreamFacts(
            pcId: pcId,
            hostSupportsSound: fact?.soundSupported ?? false,
            speaksProtocol8: fact?.speaksProtocol8 ?? network.wifi.speaksProtocol8(for: pcId),
            audioOn: audioLoc,
            audioRoute: fact?.state?.audio.parsedRoute,
            audioRouteV8: routeV8,
            audioSourceV8: sourceV8,
            receivingSound: audioLoc == .selfDevice || (health.isRunning && health.isPlaying),
            locallyMuted: isLocalAudioMuted(for: pcId),
            activeStrategy: streamAudio?.soundStrategy ?? selfRoster?.soundStrategy ?? fact?.hostSoundCapabilities.strategyActive,
            strategyLockedByHost: streamAudio?.soundStrategyLocked ?? false,
            hostPeriodMs: streamAudio?.hostSoundPeriodMs,
            bitrateKbps: streamAudio?.bitrateKbps,
            channels: streamAudio?.channels ?? selfRoster?.audioChannels ?? 2,
            capturedChannels: streamAudio?.capturedChannels ?? fact?.state?.multiStream?.capturedAudioChannels,
            recovering: streamAudio?.recovering ?? false,
            outputDeviceName: health.outputDeviceName,
            hardwareMaxOutputChannels: health.hardwareMaxOutputChannels,
            frameDurationMs: health.frameDurationMs,
            castTargetName: castTarget,
            isMoonlight: false
        )
    }

    func multiStreamFacts(for pcId: String) -> MultiStreamFacts {
        let fact = screenPlayFacts.pcs.first { $0.id == pcId }
        return buildMultiStreamFacts(from: fact)
    }

    // MARK: - D-108 Superimposed Controls Preferences & Auto-Arbitration

    var playOverlayOpacity: Double {
        padArrange.overlayOpacity
    }

    var padStickBehavior: PadStickBehavior {
        padArrange.stickBehavior
    }

    var padHapticsEnabled: Bool {
        padArrange.hapticsEnabled
    }

    var padHybridPreset: HybridPreset {
        padArrange.hybridPreset
    }

    var playQuickPillVisibility: QuickPillVisibility {
        padArrange.quickPillVisibility
    }

    func setPlayOverlayOpacity(_ value: Double) {
        padArrange.setOverlayOpacity(value)
    }

    func setPadStickBehavior(_ behavior: PadStickBehavior) {
        padArrange.setStickBehavior(behavior)
    }

    func setPadHapticsEnabled(_ enabled: Bool) {
        padArrange.setHapticsEnabled(enabled)
    }

    func setPadHybridPreset(_ preset: HybridPreset) {
        padArrange.setHybridPreset(preset)
    }

    func setPlayQuickPillVisibility(_ visibility: QuickPillVisibility) {
        padArrange.setQuickPillVisibility(visibility)
    }

    var hasPhysicalControllerConnected: Bool {
        pads.slots.contains(where: \.readable)
    }

    func resolvedPlayControlMode(for pcId: String, appId: String?, isDesktop: Bool) -> PlayControlMode {
        let appKey = "\(pcId)::\(appId ?? "default")"
        if let override = sessionControlModes.state[appKey] {
            return override
        }
        let plan = resolveInputOwnership(InputOwnershipFacts(
            platform: platformFamily,
            isPlaySurfaceActive: true,
            isSceneActive: true,
            sessionMode: isDesktop ? .desktop : .game,
            hasPhysicalController: hasPhysicalControllerConnected,
            hasOnScreenPadBound: network.hub.bindings[onScreenSlotId] == pcId,
            rememberedTouchMode: padArrange.rememberedControlMode(forAppKey: appKey)
        ))
        return plan.resolvedTouchControlMode
    }

    func rememberPlayControlMode(_ mode: PlayControlMode, for pcId: String, appId: String?) {
        let appKey = "\(pcId)::\(appId ?? "default")"
        var next = sessionControlModes.state
        next[appKey] = mode
        sessionControlModes.set(next)
        padArrange.setRememberedControlMode(mode, forAppKey: appKey)
        if mode.showsGamepad, network.hub.bindings[onScreenSlotId] == nil {
            bind(slotId: onScreenSlotId, to: pcId)
        }
    }

    func updatePictureViewportTransform(zoom: Float, panX: Float, panY: Float) {
        if let source = activePictureFrameSource() {
            source.viewport.update(scale: zoom, panNdcX: panX, panNdcY: panY, wakeFrames: source.frames)
        }
    }

    internal func buildMultiStreamFacts(from fact: PcScreenFact?) -> MultiStreamFacts {
        guard let state = fact?.state, let meta = state.multiStream, meta.enabled else {
            return MultiStreamFacts()
        }
        let mine = state.roster.first(where: \.isSelf)
        let cap = state.capacity
        let activeVideo = meta.activeVideoStreams ?? state.roster.count
        let otherVideo = meta.otherActiveVideoStreams ?? state.roster.count(where: { !$0.isSelf })
        let conflict = fact.flatMap { screen.pcSessionStates[$0.id]?.joinConflict }
        return MultiStreamFacts(
            enabled: true,
            callerRole: meta.callerRole,
            isAdmin: meta.isAdmin,
            panicMuted: meta.panicMuted,
            activeStreams: meta.activeStreamCount ?? cap?.activeStreams ?? state.roster.count,
            activeViewerCount: meta.activeViewerCount,
            activeVideoStreams: activeVideo,
            otherActiveVideoStreams: otherVideo,
            maxStreams: cap?.maxStreams ?? meta.maxConcurrentStreams,
            activeVirtualDisplays: cap?.activeVirtualDisplays ?? state.displays.filter(\.isVirtual).count,
            maxVirtualDisplays: cap?.maxVirtualDisplays ?? meta.maxVirtualDisplays,
            canJoinActiveStream: meta.canJoinActiveStream ?? (otherVideo > 0),
            canStartSeparateScreen: meta.canStartSeparateScreen,
            canCreateVirtualDisplayFlag: meta.canCreateVirtualDisplay,
            hasUnusedPhysicalDisplay: meta.hasUnusedPhysicalDisplay,
            separateScreenReason: meta.separateScreenReason,
            virtualDisplayUnavailableReason: meta.virtualDisplayUnavailableReason,
            virtualDisplayDriver: state.virtualDisplayDriver,
            displays: state.displays,
            roster: state.roster,
            sessions: meta.sessions,
            myStreamId: state.myStreamId ?? mine?.streamId,
            myInputPolicy: mine?.inputPolicy,
            myPendingApproval: mine?.pendingApproval ?? false,
            joinConflict: conflict
        )
    }
}
