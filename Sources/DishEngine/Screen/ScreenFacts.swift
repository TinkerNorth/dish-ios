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

/// User route intent inside the rich `Audio stream` sheet & tvOS drawer (`D-105`, `D-110`).
package enum PlayAudioRouteChoice: String, Equatable, Hashable, Sendable, CaseIterable {
    case withScreen
    case both
    case pcOnly
    case off
    case bringHere
}

/// Complete structural audio stream facts for the live `Audio stream` sheet / tvOS drawer.
package struct AudioStreamFacts: Equatable, Sendable {
    package var pcId: String
    package var hostSupportsSound: Bool
    package var speaksProtocol8: Bool
    package var audioOn: ScreenAudioLocation
    package var audioRoute: ScreenAudioRoute?
    package var audioRouteV8: StreamAudioRouteV8?
    package var audioSourceV8: ScreenAudioSourceV8?
    package var receivingSound: Bool
    package var locallyMuted: Bool
    package var activeStrategy: String?
    package var strategyLockedByHost: Bool
    package var hostPeriodMs: Double?
    package var bitrateKbps: Int?
    package var channels: Int
    package var capturedChannels: Int?
    package var recovering: Bool
    package var outputDeviceName: String
    package var hardwareMaxOutputChannels: Int
    package var frameDurationMs: Double
    package var castTargetName: String?
    package var isMoonlight: Bool

    package init(
        pcId: String = "",
        hostSupportsSound: Bool = false,
        speaksProtocol8: Bool = false,
        audioOn: ScreenAudioLocation = .none,
        audioRoute: ScreenAudioRoute? = nil,
        audioRouteV8: StreamAudioRouteV8? = nil,
        audioSourceV8: ScreenAudioSourceV8? = nil,
        receivingSound: Bool = false,
        locallyMuted: Bool = false,
        activeStrategy: String? = nil,
        strategyLockedByHost: Bool = false,
        hostPeriodMs: Double? = nil,
        bitrateKbps: Int? = nil,
        channels: Int = 2,
        capturedChannels: Int? = nil,
        recovering: Bool = false,
        outputDeviceName: String = "",
        hardwareMaxOutputChannels: Int = 2,
        frameDurationMs: Double = 5.0,
        castTargetName: String? = nil,
        isMoonlight: Bool = false
    ) {
        self.pcId = pcId
        self.hostSupportsSound = hostSupportsSound
        self.speaksProtocol8 = speaksProtocol8
        self.audioOn = audioOn
        self.audioRoute = audioRoute
        self.audioRouteV8 = audioRouteV8
        self.audioSourceV8 = audioSourceV8
        self.receivingSound = receivingSound
        self.locallyMuted = locallyMuted
        self.activeStrategy = activeStrategy
        self.strategyLockedByHost = strategyLockedByHost
        self.hostPeriodMs = hostPeriodMs
        self.bitrateKbps = bitrateKbps
        self.channels = channels
        self.capturedChannels = capturedChannels
        self.recovering = recovering
        self.outputDeviceName = outputDeviceName
        self.hardwareMaxOutputChannels = hardwareMaxOutputChannels
        self.frameDurationMs = frameDurationMs
        self.castTargetName = castTargetName
        self.isMoonlight = isMoonlight
    }
}

/// Protocol 8 multi-stream facts exposed on `ScreenPlayFacts` for the Play overlay,
/// Join choice sheet, and Admin Roster drawer/sheet (`D-106`, `D-112`, `MS-IOS-01..08`).
package struct MultiStreamFacts: Equatable, Sendable {
    package var enabled: Bool
    package var callerRole: String
    package var isAdmin: Bool
    package var panicMuted: Bool
    package var activeStreams: Int
    package var activeViewerCount: Int
    package var activeVideoStreams: Int
    package var otherActiveVideoStreams: Int
    package var maxStreams: Int
    package var activeVirtualDisplays: Int
    package var maxVirtualDisplays: Int
    package var canJoinActiveStream: Bool
    package var canStartSeparateScreen: Bool
    package var canCreateVirtualDisplayFlag: Bool?
    package var hasUnusedPhysicalDisplay: Bool
    package var separateScreenReason: String?
    package var virtualDisplayUnavailableReason: String?
    package var virtualDisplayDriver: VirtualDisplayDriverDto?
    package var displays: [HostDisplayDto]
    package var roster: [StreamRosterEntryDto]
    package var sessions: [MultiStreamSessionSummaryDto]
    package var myStreamId: String?
    package var myInputPolicy: StreamInputPolicyDto?
    package var myPendingApproval: Bool
    package var joinConflict: MultiStreamConflictNotice?

    package var canCreateVirtualDisplay: Bool {
        if let explicit = canCreateVirtualDisplayFlag {
            return explicit
        }
        return maxVirtualDisplays > 0 && activeVirtualDisplays < maxVirtualDisplays
    }

    package var hasOtherActiveViewers: Bool {
        otherActiveVideoStreams > 0
            || roster.contains { !$0.isSelf }
            || sessions.contains { !$0.isOwn && $0.viewerCount > 0 }
    }

    package var unusedPhysicalDisplays: [HostDisplayDto] {
        displays.filter { !$0.isVirtual && $0.attachCount == 0 }
    }

    package var preferredAttachDisplayId: String? {
        sessions.first(where: { $0.joinable && !$0.displayId.isEmpty })?.displayId
            ?? displays.first(where: { $0.attachCount > 0 })?.id
            ?? displays.first(where: \.primary)?.id
            ?? displays.first?.id
    }

    package init(
        enabled: Bool = false,
        callerRole: String = "guest",
        isAdmin: Bool = false,
        panicMuted: Bool = false,
        activeStreams: Int = 0,
        activeViewerCount: Int? = nil,
        activeVideoStreams: Int = 0,
        otherActiveVideoStreams: Int = 0,
        maxStreams: Int = 1,
        activeVirtualDisplays: Int = 0,
        maxVirtualDisplays: Int = 0,
        canJoinActiveStream: Bool = false,
        canStartSeparateScreen: Bool? = nil,
        canCreateVirtualDisplayFlag: Bool? = nil,
        hasUnusedPhysicalDisplay: Bool? = nil,
        separateScreenReason: String? = nil,
        virtualDisplayUnavailableReason: String? = nil,
        virtualDisplayDriver: VirtualDisplayDriverDto? = nil,
        displays: [HostDisplayDto] = [],
        roster: [StreamRosterEntryDto] = [],
        sessions: [MultiStreamSessionSummaryDto] = [],
        myStreamId: String? = nil,
        myInputPolicy: StreamInputPolicyDto? = nil,
        myPendingApproval: Bool = false,
        joinConflict: MultiStreamConflictNotice? = nil
    ) {
        self.enabled = enabled
        self.callerRole = callerRole
        self.isAdmin = isAdmin || callerRole == "admin"
        self.panicMuted = panicMuted
        self.activeStreams = activeStreams
        let attachedTotal = displays.reduce(0) { $0 + $1.attachCount }
        self.activeViewerCount = activeViewerCount ?? max(activeVideoStreams, max(attachedTotal, roster.count))
        self.activeVideoStreams = activeVideoStreams
        self.otherActiveVideoStreams = otherActiveVideoStreams
        self.maxStreams = maxStreams
        self.activeVirtualDisplays = activeVirtualDisplays
        self.maxVirtualDisplays = maxVirtualDisplays
        self.canJoinActiveStream = canJoinActiveStream
        let unusedPhysical = hasUnusedPhysicalDisplay ?? displays.contains { !$0.isVirtual && $0.attachCount == 0 }
        self.hasUnusedPhysicalDisplay = unusedPhysical
        self.canCreateVirtualDisplayFlag = canCreateVirtualDisplayFlag
        let canCreateVd = canCreateVirtualDisplayFlag ?? (maxVirtualDisplays > 0 && activeVirtualDisplays < maxVirtualDisplays)
        self.canStartSeparateScreen = canStartSeparateScreen ?? (unusedPhysical || canCreateVd)
        self.separateScreenReason = separateScreenReason
        self.virtualDisplayUnavailableReason = virtualDisplayUnavailableReason
        self.virtualDisplayDriver = virtualDisplayDriver
        self.displays = displays
        self.roster = roster
        self.sessions = sessions
        self.myStreamId = myStreamId
        self.myInputPolicy = myInputPolicy
        self.myPendingApproval = myPendingApproval
        self.joinConflict = joinConflict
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
    package var picturePlayOverlayStack: PlayOverlayStack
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
    package var pictureHasLiveVideoOverrides: Bool
    package var pictureHasLiveAudioOverrides: Bool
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
        picturePlayOverlayStack: PlayOverlayStack = PlayOverlayStack(),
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
        pictureHasLiveVideoOverrides: Bool? = nil,
        pictureHasLiveAudioOverrides: Bool? = nil,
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
        self.picturePlayOverlayStack = picturePlayOverlayStack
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
        self.pictureHasLiveVideoOverrides = pictureHasLiveVideoOverrides ?? pictureHasLiveSessionOverrides
        self.pictureHasLiveAudioOverrides = pictureHasLiveAudioOverrides ?? false
        self.pictureDiagnosticFix = pictureDiagnosticFix
        self.displayMetrics = displayMetrics
        self.pictureCapabilityGate = pictureCapabilityGate
        self.moonlightAppsByPc = moonlightAppsByPc
        self.pictureAudioStreamFacts = pictureAudioStreamFacts
        self.pictureMultiStreamFacts = pictureMultiStreamFacts
        self.pictureIsSatellite = pictureIsSatellite
    }
}
