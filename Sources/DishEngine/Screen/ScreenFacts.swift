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

/// Priority-ordered status word shown inside `PlayPill` over a live PC picture.
package enum PicturePillStatus: Equatable {
    case starting
    case stoppedResponding
    case screenNotAvailable
    case closing
    case stillRunning
    case couldntPlaySound
    case soundOff
}

/// Complete per-PC screen & sound facts observed by Home Play cards and PC detail.
package struct PcScreenFact: Equatable, Identifiable {
    package var id: String
    package var pcName: String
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
    package var state: ScreenStateResponse?
    package var stats: ScreenStreamStats
    package var targets: ScreenTargetsResponse
    package var pendingAppId: String?
    package var closingAppIds: Set<String>
    package var stillRunningNotice: Bool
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

    package init(
        id: String,
        pcName: String,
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
        state: ScreenStateResponse? = nil,
        stats: ScreenStreamStats = ScreenStreamStats(),
        targets: ScreenTargetsResponse = ScreenTargetsResponse(),
        pendingAppId: String? = nil,
        closingAppIds: Set<String> = [],
        stillRunningNotice: Bool = false,
        soundErrorNotice: Bool = false,
        soundOffNotice: Bool = false,
        pictureFailedNotice: Bool = false
    ) {
        self.id = id
        self.pcName = pcName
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
        self.state = state
        self.stats = stats
        self.targets = targets
        self.pendingAppId = pendingAppId
        self.closingAppIds = closingAppIds
        self.stillRunningNotice = stillRunningNotice
        self.soundErrorNotice = soundErrorNotice
        self.soundOffNotice = soundOffNotice
        self.pictureFailedNotice = pictureFailedNotice
    }
}

/// Narrow observable slice for Home's `Play` section, PC detail's `Screen and sound`
/// section, and the full-screen Picture Play surface.
package struct ScreenPlayFacts: Equatable {
    package var pcs: [PcScreenFact]
    package var activePicturePcId: String?
    package var activePicturePcName: String?
    package var pictureStats: ScreenStreamStats
    package var picturePillHidden: Bool
    package var pictureAppId: String?
    package var pictureAppName: String?
    package var pictureAppIsDesktop: Bool
    package var pictureSoundHere: Bool
    package var pictureSoundSupported: Bool
    package var pictureStatus: PicturePillStatus?
    package var displayMaxFps: Int
    package var onScreenBoundToPicturePc: Bool

    package init(
        pcs: [PcScreenFact] = [],
        activePicturePcId: String? = nil,
        activePicturePcName: String? = nil,
        pictureStats: ScreenStreamStats = ScreenStreamStats(),
        picturePillHidden: Bool = false,
        pictureAppId: String? = nil,
        pictureAppName: String? = nil,
        pictureAppIsDesktop: Bool = false,
        pictureSoundHere: Bool = false,
        pictureSoundSupported: Bool = false,
        pictureStatus: PicturePillStatus? = nil,
        displayMaxFps: Int = 60,
        onScreenBoundToPicturePc: Bool = false
    ) {
        self.pcs = pcs
        self.activePicturePcId = activePicturePcId
        self.activePicturePcName = activePicturePcName
        self.pictureStats = pictureStats
        self.picturePillHidden = picturePillHidden
        self.pictureAppId = pictureAppId
        self.pictureAppName = pictureAppName
        self.pictureAppIsDesktop = pictureAppIsDesktop
        self.pictureSoundHere = pictureSoundHere
        self.pictureSoundSupported = pictureSoundSupported
        self.pictureStatus = pictureStatus
        self.displayMaxFps = displayMaxFps
        self.onScreenBoundToPicturePc = onScreenBoundToPicturePc
    }
}
