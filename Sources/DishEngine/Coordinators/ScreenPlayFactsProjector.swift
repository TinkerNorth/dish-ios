// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Pure `@MainActor` projector assembling `HomePlayCardsFacts`, `ScreenPlayFacts`,
/// `AudioStreamFacts`, and `MultiStreamFacts` from live Screen, Moonlight,
/// PlayOverlay, and StreamSettings state without any mutation or side effects.
@MainActor
struct ScreenPlayFactsProjector {
    let network: NetworkStack
    let screen: ScreenSessionManager
    let playOverlay: PlayOverlayController
    let streaming: StreamingPreferenceStore
    let streamSettings: StreamSettingsCoordinator
    let library: GameLibraryCoordinator
    let desktopInput: PlayDesktopInputCoordinator
    let isLocalAudioMuted: @MainActor (String) -> Bool
    let readAttemptNotice: @MainActor (String) -> ConnectionFailure?

    var homePlayCardsFacts: HomePlayCardsFacts {
        let pcs = network.hub.connectionsWithoutLatency.compactMap { row -> PcScreenFact? in
            switch row.kind {
            case .satellite: buildPcScreenFact(for: row)
            case .moonlight: buildMoonlightPcScreenFact(for: row)
            case .bluetooth: nil
            }
        }
        return HomePlayCardsFacts(pcs: pcs, moonlightAppsByPc: library.buildMoonlightAppsByPc())
    }

    var activePictureFacts: ActivePictureFacts {
        if let hostId = network.moonlight.activeVideoHostId {
            return buildMoonlightActivePictureFacts(hostId: hostId)
        }
        return buildSatelliteActivePictureFacts()
    }

    var playOverlayFacts: PlayOverlayFacts {
        if let hostId = network.moonlight.activeVideoHostId {
            return buildMoonlightPlayOverlayFacts(hostId: hostId)
        }
        return buildSatellitePlayOverlayFacts()
    }

    var screenPlayFacts: ScreenPlayFacts {
        let cards = homePlayCardsFacts
        if let mlHostId = network.moonlight.activeVideoHostId {
            return buildMoonlightActiveScreenPlayFacts(pcs: cards.pcs, moonlightAppsByPc: cards.moonlightAppsByPc, hostId: mlHostId)
        }
        return buildSatelliteScreenPlayFacts(pcs: cards.pcs, moonlightAppsByPc: cards.moonlightAppsByPc)
    }

    func multiStreamFacts(for pcId: String) -> MultiStreamFacts {
        buildMultiStreamFacts(from: singlePcScreenFact(for: pcId))
    }

    private func singlePcScreenFact(for pcId: String) -> PcScreenFact? {
        guard let row = network.hub.summary(pcId) else { return nil }
        return switch row.kind {
        case .satellite: buildPcScreenFact(for: row)
        case .moonlight: buildMoonlightPcScreenFact(for: row)
        case .bluetooth: nil
        }
    }

    private func buildSatelliteActivePictureFacts() -> ActivePictureFacts {
        let activePcId = screen.activePicturePcId
        let activeFact = activePcId.flatMap(singlePcScreenFact(for:))
        let activeAppId = activeFact?.state?.app?.id
        let activeApp = activeAppId.flatMap { id in activeFact?.state?.apps.first { $0.id == id } }
        let activeIsDesktop = activeApp?.kind == "desktop" || activeAppId == ScreenDecisions.desktopAppId
        let muted = activePcId.map(isLocalAudioMuted) ?? false
        return ActivePictureFacts(
            pcId: activePcId,
            pcName: activeFact?.pcName,
            appId: activeAppId,
            appName: activeApp?.name,
            appIsDesktop: activeIsDesktop,
            isSatellite: true,
            stats: activeFact?.stats ?? ScreenStreamStats(),
            displayMaxFps: screen.displayMetrics.maxFps,
            displayMetrics: screen.displayMetrics,
            sessionInputMode: desktopInput.resolveSatelliteInputMode(pcId: activePcId, fact: activeFact, isDesktop: activeIsDesktop),
            desktopTouchStyle: desktopInput.desktopTouchStyle,
            quickSettings: activePcId.map { streamSettings.resolvedStreamSettings(for: $0, appId: activeAppId) } ?? .defaults,
            capabilityGate: activePcId.map { streamSettings.streamCapabilityGate(for: $0) },
            telemetryHudEnabled: streaming.state.playTelemetryHudEnabled,
            telemetryHudMode: streaming.state.telemetryHudMode,
            audioState: muted ? .soundOff : (activeFact?.telemetryAudioState ?? .soundOff)
        )
    }

    private func buildMoonlightActivePictureFacts(hostId: String) -> ActivePictureFacts {
        let hostName = network.moonlight.hostFor(hostId)?.name ?? hostId
        let appId = network.moonlight.activeVideoAppId
        let appName = network.moonlight.activeVideoAppName
        let isDesktop = (appName ?? "").localizedCaseInsensitiveContains("desktop")
        let locallyMuted = isLocalAudioMuted(hostId)
        return ActivePictureFacts(
            pcId: hostId,
            pcName: hostName,
            appId: appId,
            appName: appName,
            appIsDesktop: isDesktop,
            isSatellite: false,
            stats: network.moonlight.liveVideoStats(),
            displayMaxFps: screen.displayMetrics.maxFps,
            displayMetrics: screen.displayMetrics,
            sessionInputMode: desktopInput.sessionInputModes.state[hostId] ?? (isDesktop ? .desktop : .game),
            desktopTouchStyle: desktopInput.desktopTouchStyle,
            quickSettings: streamSettings.resolvedStreamSettings(for: hostId, appId: appId),
            capabilityGate: streamSettings.streamCapabilityGate(for: hostId),
            telemetryHudEnabled: streaming.state.playTelemetryHudEnabled,
            telemetryHudMode: streaming.state.telemetryHudMode,
            audioState: locallyMuted ? .soundOff : .soundOn
        )
    }

    private func buildSatellitePlayOverlayFacts() -> PlayOverlayFacts {
        let activePcId = screen.activePicturePcId
        let activeFact = activePcId.flatMap(singlePcScreenFact(for:))
        let audioFacts = activePcId.map { buildSatelliteAudioStreamFacts(for: $0, fact: activeFact) } ?? AudioStreamFacts()
        return PlayOverlayFacts(
            isOverlayVisible: playOverlay.isOverlayVisible,
            stack: playOverlay.stack,
            status: screen.currentPictureStatus(),
            stillRunningAppId: activeFact?.stillRunningAppId,
            stillRunningAppName: activeFact?.stillRunningAppName,
            soundHere: (activeFact?.hasSoundHere ?? false) && !audioFacts.locallyMuted,
            soundSupported: activeFact?.soundSupported ?? false,
            apps: (activeFact?.state?.apps ?? []).filter { !$0.hidden },
            hasLiveSessionOverrides: activePcId.map(streamSettings.hasActiveLiveSessionOverrides) ?? false,
            hasLiveVideoOverrides: activePcId.map(streamSettings.hasActiveLiveVideoOverrides) ?? false,
            hasLiveAudioOverrides: activePcId.map(streamSettings.hasActiveLiveAudioOverrides) ?? false,
            diagnosticFix: activeFact.flatMap { streamSettings.activeStreamDiagnosticFix(for: $0) },
            audioStreamFacts: audioFacts,
            multiStreamFacts: buildMultiStreamFacts(from: activeFact)
        )
    }

    private func buildMoonlightPlayOverlayFacts(hostId: String) -> PlayOverlayFacts {
        let locallyMuted = isLocalAudioMuted(hostId)
        return PlayOverlayFacts(
            isOverlayVisible: playOverlay.isOverlayVisible,
            stack: playOverlay.stack,
            status: network.moonlight.isSwitchingVideoStream ? .switching : nil,
            soundHere: !locallyMuted,
            soundSupported: true,
            apps: library.moonlightLibraryApps(for: hostId),
            hasLiveSessionOverrides: streamSettings.hasActiveLiveSessionOverrides(for: hostId),
            hasLiveVideoOverrides: streamSettings.hasActiveLiveVideoOverrides(for: hostId),
            hasLiveAudioOverrides: streamSettings.hasActiveLiveAudioOverrides(for: hostId),
            diagnosticFix: nil,
            audioStreamFacts: moonlightAudioFacts(hostId: hostId, locallyMuted: locallyMuted),
            multiStreamFacts: MultiStreamFacts()
        )
    }
}

private extension ScreenPlayFactsProjector {
    func buildSatelliteScreenPlayFacts(
        pcs: [PcScreenFact],
        moonlightAppsByPc: [String: [ScreenAppDto]]
    ) -> ScreenPlayFacts {
        let activePcId = screen.activePicturePcId
        let activeFact = activePcId.flatMap { id in pcs.first { $0.id == id } }
        let activeAppId = activeFact?.state?.app?.id
        let activeApp = activeAppId.flatMap { id in activeFact?.state?.apps.first { $0.id == id } }
        let activeIsDesktop = activeApp?.kind == "desktop" || activeAppId == ScreenDecisions.desktopAppId
        let audioFacts = activePcId.map { buildSatelliteAudioStreamFacts(for: $0, fact: activeFact) } ?? AudioStreamFacts()
        return ScreenPlayFacts(
            pcs: pcs,
            activePicturePcId: activePcId,
            activePicturePcName: activeFact?.pcName,
            pictureStats: activeFact?.stats ?? ScreenStreamStats(),
            pictureOverlayVisible: playOverlay.isOverlayVisible,
            picturePlayOverlayStack: playOverlay.stack,
            pictureTelemetryHudEnabled: streaming.state.playTelemetryHudEnabled,
            pictureTelemetryHudMode: streaming.state.telemetryHudMode,
            pictureAppId: activeAppId,
            pictureAppName: activeApp?.name,
            pictureAppIsDesktop: activeIsDesktop,
            pictureStillRunningAppId: activeFact?.stillRunningAppId,
            pictureStillRunningAppName: activeFact?.stillRunningAppName,
            pictureSoundHere: (activeFact?.hasSoundHere ?? false) && !audioFacts.locallyMuted,
            pictureSoundSupported: activeFact?.soundSupported ?? false,
            pictureAudioState: audioFacts.locallyMuted ? .soundOff : (activeFact?.telemetryAudioState ?? .soundOff),
            pictureStatus: screen.currentPictureStatus(),
            displayMaxFps: screen.displayMetrics.maxFps,
            onScreenBoundToPicturePc: activePcId != nil && network.hub.bindings[onScreenSlotId] == activePcId,
            pictureSessionInputMode: desktopInput.resolveSatelliteInputMode(pcId: activePcId, fact: activeFact, isDesktop: activeIsDesktop),
            pictureDesktopTouchStyle: desktopInput.desktopTouchStyle,
            pictureApps: (activeFact?.state?.apps ?? []).filter { !$0.hidden },
            pictureQuickSettings: activePcId.map { streamSettings.resolvedStreamSettings(for: $0, appId: activeAppId) } ?? .defaults,
            pictureHasLiveSessionOverrides: activePcId.map(streamSettings.hasActiveLiveSessionOverrides) ?? false,
            pictureHasLiveVideoOverrides: activePcId.map(streamSettings.hasActiveLiveVideoOverrides) ?? false,
            pictureHasLiveAudioOverrides: activePcId.map(streamSettings.hasActiveLiveAudioOverrides) ?? false,
            pictureDiagnosticFix: activeFact.flatMap { streamSettings.activeStreamDiagnosticFix(for: $0) },
            displayMetrics: screen.displayMetrics,
            pictureCapabilityGate: activePcId.map { streamSettings.streamCapabilityGate(for: $0) },
            moonlightAppsByPc: moonlightAppsByPc,
            pictureAudioStreamFacts: audioFacts,
            pictureMultiStreamFacts: buildMultiStreamFacts(from: activeFact),
            pictureIsSatellite: true
        )
    }

    func buildMoonlightActiveScreenPlayFacts(
        pcs: [PcScreenFact],
        moonlightAppsByPc: [String: [ScreenAppDto]],
        hostId: String
    ) -> ScreenPlayFacts {
        let hostName = network.moonlight.hostFor(hostId)?.name ?? hostId
        let appId = network.moonlight.activeVideoAppId
        let appName = network.moonlight.activeVideoAppName
        let isDesktop = (appName ?? "").localizedCaseInsensitiveContains("desktop")
        let locallyMuted = isLocalAudioMuted(hostId)
        return ScreenPlayFacts(
            pcs: pcs,
            activePicturePcId: hostId,
            activePicturePcName: hostName,
            pictureStats: network.moonlight.liveVideoStats(),
            pictureOverlayVisible: playOverlay.isOverlayVisible,
            picturePlayOverlayStack: playOverlay.stack,
            pictureTelemetryHudEnabled: streaming.state.playTelemetryHudEnabled,
            pictureTelemetryHudMode: streaming.state.telemetryHudMode,
            pictureAppId: appId,
            pictureAppName: appName,
            pictureAppIsDesktop: isDesktop,
            pictureSoundHere: !locallyMuted,
            pictureSoundSupported: true,
            pictureAudioState: locallyMuted ? .soundOff : .soundOn,
            pictureStatus: network.moonlight.isSwitchingVideoStream ? .switching : nil,
            displayMaxFps: screen.displayMetrics.maxFps,
            onScreenBoundToPicturePc: network.hub.bindings[onScreenSlotId] == hostId,
            pictureSessionInputMode: desktopInput.sessionInputModes.state[hostId] ?? (isDesktop ? .desktop : .game),
            pictureDesktopTouchStyle: desktopInput.desktopTouchStyle,
            pictureApps: moonlightAppsByPc[hostId] ?? library.moonlightLibraryApps(for: hostId),
            pictureQuickSettings: streamSettings.resolvedStreamSettings(for: hostId, appId: appId),
            pictureHasLiveSessionOverrides: streamSettings.hasActiveLiveSessionOverrides(for: hostId),
            pictureHasLiveVideoOverrides: streamSettings.hasActiveLiveVideoOverrides(for: hostId),
            pictureHasLiveAudioOverrides: streamSettings.hasActiveLiveAudioOverrides(for: hostId),
            pictureDiagnosticFix: nil,
            displayMetrics: screen.displayMetrics,
            pictureCapabilityGate: streamSettings.streamCapabilityGate(for: hostId),
            moonlightAppsByPc: moonlightAppsByPc,
            pictureAudioStreamFacts: moonlightAudioFacts(hostId: hostId, locallyMuted: locallyMuted),
            pictureIsSatellite: false
        )
    }

    func moonlightAudioFacts(hostId: String, locallyMuted: Bool) -> AudioStreamFacts {
        AudioStreamFacts(
            pcId: hostId,
            hostSupportsSound: true,
            audioOn: .selfDevice,
            audioRoute: .picture,
            receivingSound: true,
            locallyMuted: locallyMuted,
            channels: network.moonlight.activeVideoConfig?.audioChannels ?? 2,
            isMoonlight: true
        )
    }

    func buildPcScreenFact(for row: ConnectionSummary) -> PcScreenFact {
        let conn = network.wifi.get(row.id)
        let snap = screen.snapshot(for: row.id)
        let grants = network.wifi.screenGrants
        let coarseStats = ScreenStreamStats(stalled: snap.stalled, videoBlocked: snap.videoBlocked, hasPicture: snap.hasPicture)
        return PcScreenFact(
            id: row.id,
            pcName: row.name,
            isSatellite: true,
            speaksProtocol8: network.wifi.speaksProtocol8(for: row.id),
            linkState: row.live,
            notice: attemptNotice(readAttemptNotice(row.id), live: row.live),
            protocolCompat: row.compat,
            showsPlayCard: grants.showsPlayCard(for: row.id),
            screenCapabilityPresent: conn?.hostScreenPresent ?? false,
            screenSupported: conn?.hostScreenSupported ?? false,
            soundSupported: conn?.hostSoundSupported ?? false,
            hostScreenCapabilities: conn?.hostScreenCapabilities ?? ServerHostScreenCapabilities(),
            hostSoundCapabilities: conn?.hostSoundCapabilities ?? ServerHostSoundCapabilities(),
            screenGranted: conn?.screenGranted ?? false,
            screenDenyReason: conn?.screenDenyReason,
            rememberedApps: grants.rememberedApps(for: row.id),
            libraryApps: snap.libraryApps,
            scanningLibrary: snap.scanningLibrary,
            state: snap.state,
            stats: coarseStats,
            targets: snap.targets,
            preferredDestinationTarget: screen.preferredDestinationByPc[row.id],
            castOverlayMode: screen.castOverlayModeByPc[row.id] ?? .intro,
            pendingAppId: snap.pendingAppId,
            closingAppIds: snap.closingAppIds,
            stillRunningNotice: snap.stillRunningAppId != nil || snap.stillRunningNoticeUntil != nil,
            stillRunningAppId: snap.stillRunningAppId,
            stillRunningAppName: snap.stillRunningAppName,
            soundErrorNotice: snap.soundErrorNoticeUntil != nil,
            soundOffNotice: snap.soundOffNoticeUntil != nil,
            pictureFailedNotice: snap.pictureFailedNotice
        )
    }

    func buildMoonlightPcScreenFact(for row: ConnectionSummary) -> PcScreenFact? {
        guard network.moonlight.store.host(id: row.id)?.paired == true else { return nil }
        let apps = library.moonlightLibraryApps(for: row.id)
        let isActive = network.moonlight.activeVideoHostId == row.id
        var syntheticState = ScreenStateResponse()
        syntheticState.apps = apps
        if isActive, let activeAppId = network.moonlight.activeVideoAppId {
            syntheticState.app = ScreenCurrentAppDto(id: activeAppId, state: "running")
            syntheticState.video = ScreenVideoLocationDto(on: "self")
            let audioOn = isLocalAudioMuted(row.id) ? "none" : "self"
            syntheticState.audio = ScreenAudioLocationDto(on: audioOn, route: "picture")
        }
        return PcScreenFact(
            id: row.id,
            pcName: row.name,
            isSatellite: false,
            speaksProtocol8: false,
            linkState: row.live,
            notice: attemptNotice(readAttemptNotice(row.id), live: row.live),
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

    func buildSatelliteAudioStreamFacts(for pcId: String, fact: PcScreenFact?) -> AudioStreamFacts {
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
            locallyMuted: isLocalAudioMuted(pcId),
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

    func buildMultiStreamFacts(from fact: PcScreenFact?) -> MultiStreamFacts {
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
