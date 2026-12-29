// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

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
