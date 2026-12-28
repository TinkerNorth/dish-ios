// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Identifies one transient screen/sound event emitted for `ShellObserversLayer`.
package struct ScreenEventEnvelope: Equatable, Identifiable {
    package let id: UUID
    package let event: ScreenUiEvent

    package init(id: UUID = UUID(), event: ScreenUiEvent) {
        self.id = id
        self.event = event
    }
}

/// Priority-ordered transient non-blocking banner status over a live PC picture (D-96, D-103).
package enum PicturePillStatus: Equatable {
    case starting
    case applying
    case switching
    case stoppedResponding
    case screenNotAvailable
    case closing
    case stillRunning
    case couldntPlaySound
    case soundOff
}

/// Active live mid-stream reconfiguration status pill (`D-103`).
package enum PictureReconfigureStatus: Equatable, Sendable {
    case applying
    case switching
}

/// Live audio state reported in line 4 of the D-96 Telemetry HUD.
package enum TelemetryAudioState: Equatable, Sendable {
    case soundOn
    case soundOff
    case soundElsewhere
    case noSound
}

/// User route intent inside the rich `Audio stream` sheet & tvOS drawer (`D-105`).
package enum PlayAudioRouteChoice: String, Equatable, Hashable, Sendable, CaseIterable {
    case withScreen
    case off
    case bringHere
}

/// Complete structural audio stream facts for the live `Audio stream` sheet / tvOS drawer.
package struct AudioStreamFacts: Equatable, Sendable {
    package var pcId: String
    package var hostSupportsSound: Bool
    package var audioOn: ScreenAudioLocation
    package var audioRoute: ScreenAudioRoute?
    package var receivingSound: Bool
    package var locallyMuted: Bool
    package var activeStrategy: String?
    package var strategyLockedByHost: Bool
    package var hostPeriodMs: Double?
    package var bitrateKbps: Int?
    package var channels: Int
    package var castTargetName: String?
    package var isMoonlight: Bool

    package init(
        pcId: String = "",
        hostSupportsSound: Bool = false,
        audioOn: ScreenAudioLocation = .none,
        audioRoute: ScreenAudioRoute? = nil,
        receivingSound: Bool = false,
        locallyMuted: Bool = false,
        activeStrategy: String? = nil,
        strategyLockedByHost: Bool = false,
        hostPeriodMs: Double? = nil,
        bitrateKbps: Int? = nil,
        channels: Int = 2,
        castTargetName: String? = nil,
        isMoonlight: Bool = false
    ) {
        self.pcId = pcId
        self.hostSupportsSound = hostSupportsSound
        self.audioOn = audioOn
        self.audioRoute = audioRoute
        self.receivingSound = receivingSound
        self.locallyMuted = locallyMuted
        self.activeStrategy = activeStrategy
        self.strategyLockedByHost = strategyLockedByHost
        self.hostPeriodMs = hostPeriodMs
        self.bitrateKbps = bitrateKbps
        self.channels = channels
        self.castTargetName = castTargetName
        self.isMoonlight = isMoonlight
    }
}

/// Protocol 8 multi-stream facts exposed on `ScreenPlayFacts` for the Play overlay,
/// Join choice sheet, and Admin Roster drawer/sheet (`D-106`).
package struct MultiStreamFacts: Equatable, Sendable {
    package var enabled: Bool
    package var isAdmin: Bool
    package var panicMuted: Bool
    package var activeStreams: Int
    package var maxStreams: Int
    package var activeVirtualDisplays: Int
    package var maxVirtualDisplays: Int
    package var displays: [HostDisplayDto]
    package var roster: [StreamRosterEntryDto]
    package var myStreamId: String?
    package var myInputPolicy: StreamInputPolicyDto?
    package var myPendingApproval: Bool

    package var canCreateVirtualDisplay: Bool {
        maxVirtualDisplays > 0 && activeVirtualDisplays < maxVirtualDisplays
    }

    package var hasOtherActiveViewers: Bool {
        roster.contains { !$0.isSelf }
    }

    package init(
        enabled: Bool = false,
        isAdmin: Bool = false,
        panicMuted: Bool = false,
        activeStreams: Int = 0,
        maxStreams: Int = 1,
        activeVirtualDisplays: Int = 0,
        maxVirtualDisplays: Int = 0,
        displays: [HostDisplayDto] = [],
        roster: [StreamRosterEntryDto] = [],
        myStreamId: String? = nil,
        myInputPolicy: StreamInputPolicyDto? = nil,
        myPendingApproval: Bool = false
    ) {
        self.enabled = enabled
        self.isAdmin = isAdmin
        self.panicMuted = panicMuted
        self.activeStreams = activeStreams
        self.maxStreams = maxStreams
        self.activeVirtualDisplays = activeVirtualDisplays
        self.maxVirtualDisplays = maxVirtualDisplays
        self.displays = displays
        self.roster = roster
        self.myStreamId = myStreamId
        self.myInputPolicy = myInputPolicy
        self.myPendingApproval = myPendingApproval
    }
}

/// Complete per-PC screen & sound facts observed by Home Play cards and PC detail.
package struct PcScreenFact: Equatable, Identifiable {
    package var id: String
    package var pcName: String
    package var isSatellite: Bool
    package var speaksProtocol8: Bool
    package var linkState: LinkState
    package var notice: ConnectionFailure?
    package var protocolCompat: ProtocolCompat
    package var showsPlayCard: Bool
    package var screenCapabilityPresent: Bool
    package var screenSupported: Bool
    package var soundSupported: Bool
    package var hostScreenCapabilities: ServerHostScreenCapabilities
    package var hostSoundCapabilities: ServerHostSoundCapabilities
    package var screenGranted: Bool
    package var screenDenyReason: String?
    package var rememberedApps: [RememberedScreenApp]
    package var libraryApps: [ScreenAppDto]
    package var scanningLibrary: Bool
    package var state: ScreenStateResponse?
    package var stats: ScreenStreamStats
    package var targets: ScreenTargetsResponse
    package var preferredDestinationTarget: String?
    package var castOverlayMode: CastOverlayMode
    package var pendingAppId: String?
    package var closingAppIds: Set<String>
    package var stillRunningNotice: Bool
    package var stillRunningAppId: String?
    package var stillRunningAppName: String?
    package var soundErrorNotice: Bool
    package var soundOffNotice: Bool
    package var pictureFailedNotice: Bool

    package var accessDecision: ScreenAccessDecision {
        ScreenAccessDecision.resolve(
            screenCapabilityPresent: screenCapabilityPresent,
            screenSupported: screenSupported,
            granted: screenGranted,
            denyReason: screenDenyReason
        )
    }

    package var hasPictureHere: Bool {
        state?.video.placement == .selfDevice
    }

    package var hasSoundHere: Bool {
        state?.audio.location == .selfDevice
    }

    package var telemetryAudioState: TelemetryAudioState {
        guard soundSupported else { return .noSound }
        guard let location = state?.audio.location else { return .soundOff }
        switch location {
        case .selfDevice: return .soundOn
        case .otherDevice, .cast: return .soundElsewhere
        case .none: return .soundOff
        }
    }

    package init(
        id: String,
        pcName: String,
        isSatellite: Bool = true,
        speaksProtocol8: Bool = false,
        linkState: LinkState = .saved,
        notice: ConnectionFailure? = nil,
        protocolCompat: ProtocolCompat = .unknown,
        showsPlayCard: Bool = false,
        screenCapabilityPresent: Bool = false,
        screenSupported: Bool = false,
        soundSupported: Bool = false,
        hostScreenCapabilities: ServerHostScreenCapabilities = ServerHostScreenCapabilities(),
        hostSoundCapabilities: ServerHostSoundCapabilities = ServerHostSoundCapabilities(),
        screenGranted: Bool = false,
        screenDenyReason: String? = nil,
        rememberedApps: [RememberedScreenApp] = [],
        libraryApps: [ScreenAppDto] = [],
        scanningLibrary: Bool = false,
        state: ScreenStateResponse? = nil,
        stats: ScreenStreamStats = ScreenStreamStats(),
        targets: ScreenTargetsResponse = ScreenTargetsResponse(),
        preferredDestinationTarget: String? = nil,
        castOverlayMode: CastOverlayMode = .intro,
        pendingAppId: String? = nil,
        closingAppIds: Set<String> = [],
        stillRunningNotice: Bool = false,
        stillRunningAppId: String? = nil,
        stillRunningAppName: String? = nil,
        soundErrorNotice: Bool = false,
        soundOffNotice: Bool = false,
        pictureFailedNotice: Bool = false
    ) {
        self.id = id
        self.pcName = pcName
        self.isSatellite = isSatellite
        self.speaksProtocol8 = speaksProtocol8
        self.linkState = linkState
        self.notice = notice
        self.protocolCompat = protocolCompat
        self.showsPlayCard = showsPlayCard
        self.screenCapabilityPresent = screenCapabilityPresent
        self.screenSupported = screenSupported
        self.soundSupported = soundSupported
        self.hostScreenCapabilities = hostScreenCapabilities
        self.hostSoundCapabilities = hostSoundCapabilities
        self.screenGranted = screenGranted
        self.screenDenyReason = screenDenyReason
        self.rememberedApps = rememberedApps
        self.libraryApps = libraryApps
        self.scanningLibrary = scanningLibrary
        self.state = state
        self.stats = stats
        self.targets = targets
        self.preferredDestinationTarget = preferredDestinationTarget
        self.castOverlayMode = castOverlayMode
        self.pendingAppId = pendingAppId
        self.closingAppIds = closingAppIds
        self.stillRunningNotice = stillRunningNotice
        self.stillRunningAppId = stillRunningAppId
        self.stillRunningAppName = stillRunningAppName
        self.soundErrorNotice = soundErrorNotice
        self.soundOffNotice = soundOffNotice
        self.pictureFailedNotice = pictureFailedNotice
    }
}

/// Narrow observable slice for Home's `Play` section, PC detail's `Screen and sound`
/// section, and the full-screen D-96 Video-Player Play surface.
/// Does NOT carry 2 Hz live telemetry numbers so `PlayCover` and 120 Hz touch
/// layers never re-evaluate on telemetry ticks.
package struct ScreenPlayFacts: Equatable {
    package var pcs: [PcScreenFact]
    package var activePicturePcId: String?
    package var activePicturePcName: String?
    package var pictureStats: ScreenStreamStats
    package var pictureOverlayVisible: Bool
    package var pictureTelemetryHudEnabled: Bool
    package var pictureTelemetryHudMode: TelemetryHudMode
    package var pictureAppId: String?
    package var pictureAppName: String?
    package var pictureAppIsDesktop: Bool
    package var pictureStillRunningAppId: String?
    package var pictureStillRunningAppName: String?
    package var pictureSoundHere: Bool
    package var pictureSoundSupported: Bool
    package var pictureAudioState: TelemetryAudioState
    package var pictureStatus: PicturePillStatus?
    package var displayMaxFps: Int
    package var onScreenBoundToPicturePc: Bool
    package var pictureSessionInputMode: SessionInputMode
    package var pictureDesktopTouchStyle: DesktopTouchStyle
    package var pictureApps: [ScreenAppDto]
    package var pictureQuickSettings: StreamQuickSettings
    package var pictureHasLiveSessionOverrides: Bool
    package var pictureDiagnosticFix: StreamDiagnosticFix?
    package var displayMetrics: ScreenDisplayMetrics
    package var pictureCapabilityGate: StreamCapabilityGate?
    package var moonlightAppsByPc: [String: [ScreenAppDto]]
    package var pictureAudioStreamFacts: AudioStreamFacts
    package var pictureMultiStreamFacts: MultiStreamFacts
    package var pictureIsSatellite: Bool

    /// Convenience alias for tests/callers inspecting visibility.
    package var picturePillHidden: Bool {
        !pictureOverlayVisible
    }

    package init(
        pcs: [PcScreenFact] = [],
        activePicturePcId: String? = nil,
        activePicturePcName: String? = nil,
        pictureStats: ScreenStreamStats = ScreenStreamStats(),
        pictureOverlayVisible: Bool = false,
        picturePillHidden: Bool? = nil,
        pictureTelemetryHudEnabled: Bool = false,
        pictureTelemetryHudMode: TelemetryHudMode? = nil,
        pictureAppId: String? = nil,
        pictureAppName: String? = nil,
        pictureAppIsDesktop: Bool = false,
        pictureStillRunningAppId: String? = nil,
        pictureStillRunningAppName: String? = nil,
        pictureSoundHere: Bool = false,
        pictureSoundSupported: Bool = false,
        pictureAudioState: TelemetryAudioState = .soundOff,
        pictureStatus: PicturePillStatus? = nil,
        displayMaxFps: Int = 60,
        onScreenBoundToPicturePc: Bool = false,
        pictureSessionInputMode: SessionInputMode = .game,
        pictureDesktopTouchStyle: DesktopTouchStyle = .trackpad,
        pictureApps: [ScreenAppDto] = [],
        pictureQuickSettings: StreamQuickSettings = .defaults,
        pictureHasLiveSessionOverrides: Bool = false,
        pictureDiagnosticFix: StreamDiagnosticFix? = nil,
        displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
        pictureCapabilityGate: StreamCapabilityGate? = nil,
        moonlightAppsByPc: [String: [ScreenAppDto]] = [:],
        pictureAudioStreamFacts: AudioStreamFacts = AudioStreamFacts(),
        pictureMultiStreamFacts: MultiStreamFacts = MultiStreamFacts(),
        pictureIsSatellite: Bool = true
    ) {
        self.pcs = pcs
        self.activePicturePcId = activePicturePcId
        self.activePicturePcName = activePicturePcName
        self.pictureStats = pictureStats
        self.pictureOverlayVisible = picturePillHidden.map { !$0 } ?? pictureOverlayVisible
        let resolvedHudMode = pictureTelemetryHudMode ?? (pictureTelemetryHudEnabled ? .full : .off)
        self.pictureTelemetryHudMode = resolvedHudMode
        self.pictureTelemetryHudEnabled = resolvedHudMode.isVisible
        self.pictureAppId = pictureAppId
        self.pictureAppName = pictureAppName
        self.pictureAppIsDesktop = pictureAppIsDesktop
        self.pictureStillRunningAppId = pictureStillRunningAppId
        self.pictureStillRunningAppName = pictureStillRunningAppName
        self.pictureSoundHere = pictureSoundHere
        self.pictureSoundSupported = pictureSoundSupported
        self.pictureAudioState = pictureAudioState
        self.pictureStatus = pictureStatus
        self.displayMaxFps = displayMaxFps
        self.onScreenBoundToPicturePc = onScreenBoundToPicturePc
        self.pictureSessionInputMode = pictureSessionInputMode
        self.pictureDesktopTouchStyle = pictureDesktopTouchStyle
        self.pictureApps = pictureApps
        self.pictureQuickSettings = pictureQuickSettings
        self.pictureHasLiveSessionOverrides = pictureHasLiveSessionOverrides
        self.pictureDiagnosticFix = pictureDiagnosticFix
        self.displayMetrics = displayMetrics
        self.pictureCapabilityGate = pictureCapabilityGate
        self.moonlightAppsByPc = moonlightAppsByPc
        self.pictureAudioStreamFacts = pictureAudioStreamFacts
        self.pictureMultiStreamFacts = pictureMultiStreamFacts
        self.pictureIsSatellite = pictureIsSatellite
    }
}
