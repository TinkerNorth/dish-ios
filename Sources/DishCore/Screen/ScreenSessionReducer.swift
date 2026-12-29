// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure Protocol v6/7 + v8 + Moonlight Screen Session reducer (`arch/03` Phase 0,
// `MS-IOS-01..08`, `MS-TVOS-01..03`, `ERR-WIRE-05..13`). Guarantees HTTP 201
// direct media open, Guest `GET /api/screen` immunity, `SCREEN_NOT_GRANTED`-only
// grant revocation, omit-`app` on attach, non-destructive 409/503 conflict
// surfacing, unified Leave/Background, and canonical dynamic Play CTAs.

import Foundation

/// Protocol 8 audio route values (`ERR-WIRE-08`).
package enum ScreenAudioRouteV8: String, Codable, Equatable, Hashable, Sendable {
    case withStream = "with_stream"
    case deviceOnly = "device_only"
    case pcOnly = "pc_only"
    case both
    case off

    package init(fromLegacyAudio raw: String?) {
        switch raw {
        case "self": self = .deviceOnly
        case "none": self = .off
        default: self = .withStream
        }
    }
}

/// Protocol 8 audio capture source selector (`ERR-WIRE-08`, `D-110`).
package enum ScreenAudioSourceV8: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case systemDefault = "system_default"
    case appProcess = "app_process"
    case excludeVoice = "exclude_voice"

    package init(wireName: String?) {
        switch wireName {
        case "app_process": self = .appProcess
        case "exclude_voice": self = .excludeVoice
        default: self = .systemDefault
        }
    }
}

/// Canonical 6-state virtual display driver version state (`ERR-WIRE-10`, `MS-IOS-02`).
package enum VirtualDisplayDriverVersionState: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case current
    case outdated
    case newer
    case notInstalled = "not_installed"
    case unhealthy
    case unknown

    package init(wireName: String?) {
        switch wireName?.lowercased() {
        case "current": self = .current
        case "outdated": self = .outdated
        case "newer": self = .newer
        case "not_installed", "notinstalled": self = .notInstalled
        case "unhealthy": self = .unhealthy
        default: self = .unknown
        }
    }
}

/// Single source of truth for WHO owns the local media lane on one PC.
package enum ActiveMediaOwnership: Equatable, Hashable, Sendable {
    case none
    case legacy(streamId: UInt32, video: Bool, audio: Bool, audioRoute: ScreenAudioRoute)
    case v8(streamId: String, numericStreamId: UInt32, displayId: String?, audioRoute: ScreenAudioRouteV8)
    case moonlight(hostId: String, appId: String?)
}

/// Truthful primary Play CTA derived from `ScreenPcState` (`D-112`, `MS-IOS-06`).
package enum ScreenPlayCtaKind: Equatable, Hashable, Sendable {
    case play
    case returnToStream
    case joinStream
    case moveScreenHere
    case openCastRemote
}

/// HTTP operation context for structured v8 error handling.
package enum ScreenHttpOperation: Equatable, Hashable, Sendable {
    case createStream
    case patchStream
    case deleteStream
    case fetchState
    case fetchDisplays
    case fetchStreams
}

/// Explicit non-destructive conflict recovery surfaced on HTTP 409/503 (`MS-IOS-07`).
package struct MultiStreamConflictNotice: Equatable, Hashable, Sendable {
    package let code: String
    package let message: String
    package let fallbackAttachDisplayId: String?
    package let maxVirtualDisplays: Int?
    package let installedVersion: String?
    package let bundledVersion: String?

    package init(
        code: String,
        message: String,
        fallbackAttachDisplayId: String? = nil,
        maxVirtualDisplays: Int? = nil,
        installedVersion: String? = nil,
        bundledVersion: String? = nil
    ) {
        self.code = code
        self.message = message
        self.fallbackAttachDisplayId = fallbackAttachDisplayId
        self.maxVirtualDisplays = maxVirtualDisplays
        self.installedVersion = installedVersion
        self.bundledVersion = bundledVersion
    }
}

/// Pure display source projection for `ScreenPcState`.
package struct ScreenDisplayInfo: Equatable, Hashable, Sendable {
    package let id: String
    package let label: String
    package let isVirtual: Bool
    package let attachCount: Int

    package init(id: String, label: String = "", isVirtual: Bool = false, attachCount: Int = 0) {
        self.id = id
        self.label = label
        self.isVirtual = isVirtual
        self.attachCount = attachCount
    }
}

/// Pure 6-state virtual display driver capability projection (`ERR-WIRE-10`).
package struct VirtualDisplayDriverInfo: Equatable, Hashable, Sendable {
    package let installed: Bool
    package let version: String?
    package let bundledVersion: String?
    package let versionState: String?
    package let maxDisplays: Int

    package var isReady: Bool {
        guard installed else { return false }
        return versionState == "current" || versionState == "newer" || versionState == nil
    }

    package init(
        installed: Bool = false,
        version: String? = nil,
        bundledVersion: String? = nil,
        versionState: String? = nil,
        maxDisplays: Int = 0
    ) {
        self.installed = installed
        self.version = version
        self.bundledVersion = bundledVersion
        self.versionState = versionState
        self.maxDisplays = maxDisplays
    }
}

/// Pure privacy-safe session summary projection (`ERR-WIRE-07/11`).
package struct ScreenSessionSummaryInfo: Equatable, Hashable, Sendable {
    package let displayId: String
    package let viewerCount: Int
    package let isOwn: Bool
    package let activeAppId: String?
    package let activeAppName: String?

    package init(
        displayId: String,
        viewerCount: Int = 0,
        isOwn: Bool = false,
        activeAppId: String? = nil,
        activeAppName: String? = nil
    ) {
        self.displayId = displayId
        self.viewerCount = viewerCount
        self.isOwn = isOwn
        self.activeAppId = activeAppId
        self.activeAppName = activeAppName
    }
}

/// Pure media lane offer created from HTTP 201 `POST /api/screen/streams` (`ERR-WIRE-05`).
package struct ScreenStreamOfferInfo: Equatable, Hashable, Sendable {
    package let streamId: String
    package let numericStreamId: UInt32
    package let port: Int
    package let salt: String
    package let viewerTag: String
    package let aead: String
    package let audioChannels: Int
    package let capturedChannels: Int?

    package init(
        streamId: String,
        numericStreamId: UInt32,
        port: Int,
        salt: String,
        viewerTag: String,
        aead: String,
        audioChannels: Int = 2,
        capturedChannels: Int? = nil
    ) {
        self.streamId = streamId
        self.numericStreamId = numericStreamId
        self.port = port
        self.salt = salt
        self.viewerTag = viewerTag
        self.aead = aead
        self.audioChannels = audioChannels
        self.capturedChannels = capturedChannels
    }
}

/// Pure `GET /api/screen` projection consumed by `ScreenPcState`.
package struct ScreenPcSnapshot: Equatable, Sendable {
    package let videoPlacement: ScreenVideoPlacement
    package let activeViewerCount: Int
    package let activeVideoStreams: Int
    package let otherActiveVideoStreams: Int
    package let canCreateVirtualDisplay: Bool?
    package let canStartSeparateScreen: Bool?
    package let separateScreenReason: String?
    package let virtualDisplayUnavailableReason: String?
    package let maxVirtualDisplays: Int
    package let activeVirtualDisplays: Int
    package let selfStreamId: String?
    package let selfDisplayId: String?
    package let rosterCount: Int
    package let hasOtherRosterMember: Bool
    package let displays: [ScreenDisplayInfo]
    package let sessions: [ScreenSessionSummaryInfo]

    package init(
        videoPlacement: ScreenVideoPlacement = .none,
        activeViewerCount: Int = 0,
        activeVideoStreams: Int = 0,
        otherActiveVideoStreams: Int = 0,
        canCreateVirtualDisplay: Bool? = nil,
        canStartSeparateScreen: Bool? = nil,
        separateScreenReason: String? = nil,
        virtualDisplayUnavailableReason: String? = nil,
        maxVirtualDisplays: Int = 0,
        activeVirtualDisplays: Int = 0,
        selfStreamId: String? = nil,
        selfDisplayId: String? = nil,
        rosterCount: Int = 0,
        hasOtherRosterMember: Bool = false,
        displays: [ScreenDisplayInfo] = [],
        sessions: [ScreenSessionSummaryInfo] = []
    ) {
        self.videoPlacement = videoPlacement
        self.activeViewerCount = activeViewerCount
        self.activeVideoStreams = activeVideoStreams
        self.otherActiveVideoStreams = otherActiveVideoStreams
        self.canCreateVirtualDisplay = canCreateVirtualDisplay
        self.canStartSeparateScreen = canStartSeparateScreen
        self.separateScreenReason = separateScreenReason
        self.virtualDisplayUnavailableReason = virtualDisplayUnavailableReason
        self.maxVirtualDisplays = maxVirtualDisplays
        self.activeVirtualDisplays = activeVirtualDisplays
        self.selfStreamId = selfStreamId
        self.selfDisplayId = selfDisplayId
        self.rosterCount = rosterCount
        self.hasOtherRosterMember = hasOtherRosterMember
        self.displays = displays
        self.sessions = sessions
    }
}

/// Pure per-PC Screen control-plane state (`arch/03` Phase 0).
package struct ScreenPcState: Equatable, Sendable {
    package var speaksProtocol8 = false
    package var screenGranted = false
    package var snapshot: ScreenPcSnapshot?
    package var displays: [ScreenDisplayInfo] = []
    package var virtualDisplayDriver = VirtualDisplayDriverInfo()
    package var maxVirtualDisplays = 0
    package var activeVirtualDisplays = 0
    package var ownership: ActiveMediaOwnership = .none
    package var joinConflict: MultiStreamConflictNotice?

    package init(
        speaksProtocol8: Bool = false,
        screenGranted: Bool = false,
        snapshot: ScreenPcSnapshot? = nil,
        displays: [ScreenDisplayInfo] = [],
        virtualDisplayDriver: VirtualDisplayDriverInfo = VirtualDisplayDriverInfo(),
        maxVirtualDisplays: Int = 0,
        activeVirtualDisplays: Int = 0,
        ownership: ActiveMediaOwnership = .none,
        joinConflict: MultiStreamConflictNotice? = nil
    ) {
        self.speaksProtocol8 = speaksProtocol8
        self.screenGranted = screenGranted
        self.snapshot = snapshot
        self.displays = displays
        self.virtualDisplayDriver = virtualDisplayDriver
        self.maxVirtualDisplays = maxVirtualDisplays
        self.activeVirtualDisplays = activeVirtualDisplays
        self.ownership = ownership
        self.joinConflict = joinConflict
    }

    package var isSelfStreaming: Bool {
        switch ownership {
        case .none:
            snapshot?.videoPlacement == .selfDevice || snapshot?.selfStreamId != nil
        case let .legacy(_, video, _, _):
            video
        case .v8, .moonlight:
            true
        }
    }

    package var effectiveDisplays: [ScreenDisplayInfo] {
        displays.isEmpty ? (snapshot?.displays ?? []) : displays
    }

    package var unusedPhysicalDisplays: [ScreenDisplayInfo] {
        effectiveDisplays.filter { !$0.isVirtual && $0.attachCount == 0 }
    }

    /// Authoritative total active viewers across Guest-safe fields (`MS-IOS-06`, `MS-TVOS-03`).
    package var activeViewerCount: Int {
        let fromMeta = max(snapshot?.activeViewerCount ?? 0, snapshot?.activeVideoStreams ?? 0)
        let fromDisplays = effectiveDisplays.reduce(0) { $0 + max(0, $1.attachCount) }
        let fromSessions = (snapshot?.sessions ?? []).reduce(0) { $0 + max(0, $1.viewerCount) }
        let fromRoster = snapshot?.rosterCount ?? 0
        return max(fromMeta, max(fromDisplays, max(fromSessions, fromRoster)))
    }

    /// True whenever another device is actively streaming on this PC (Guest-safe, `MS-IOS-03`).
    package var hasOtherActiveStream: Bool {
        guard let snap = snapshot else { return false }
        if snap.videoPlacement == .otherDevice || snap.otherActiveVideoStreams > 0 || snap.hasOtherRosterMember {
            return true
        }
        if snap.sessions.contains(where: { !$0.isOwn && $0.viewerCount > 0 }) {
            return true
        }
        let ownDisplayId: String? = switch ownership {
        case let .v8(_, _, displayId, _): displayId
        default: snap.selfDisplayId
        }
        return effectiveDisplays.contains { $0.attachCount > 0 && $0.id != ownDisplayId }
    }

    /// Preferred active display to attach to when joining a live session (`MS-IOS-07`).
    package var preferredAttachDisplayId: String {
        if let sessionDisplay = snapshot?.sessions.first(where: { $0.viewerCount > 0 })?.displayId, !sessionDisplay.isEmpty {
            return sessionDisplay
        }
        if let activeDisplay = effectiveDisplays.first(where: { $0.attachCount > 0 })?.id, !activeDisplay.isEmpty {
            return activeDisplay
        }
        return effectiveDisplays.first?.id ?? "primary"
    }

    /// Canonical snake_case reason when creating a virtual display is unavailable (`ERR-WIRE-06`).
    package var resolvedVirtualUnavailableReason: String? {
        if let wire = snapshot?.virtualDisplayUnavailableReason, !wire.isEmpty {
            return wire
        }
        if !virtualDisplayDriver.installed {
            return virtualDisplayDriver.versionState == "unhealthy" ? "driver_unhealthy" : "driver_not_installed"
        }
        if virtualDisplayDriver.versionState == "outdated" {
            return "driver_outdated"
        }
        if virtualDisplayDriver.versionState == "unhealthy" {
            return "driver_unhealthy"
        }
        let cap = maxVirtualDisplays > 0 ? maxVirtualDisplays : (snapshot?.maxVirtualDisplays ?? 0)
        let active = activeVirtualDisplays > 0 ? activeVirtualDisplays : (snapshot?.activeVirtualDisplays ?? 0)
        return (cap > 0 && active >= cap) ? "limit_reached" : nil
    }

    /// True if a new virtual display can be created right now (`ERR-WIRE-10`: `"current"` or `"newer"`).
    package var canCreateVirtualDisplay: Bool {
        if let explicit = snapshot?.canCreateVirtualDisplay {
            return explicit
        }
        let cap = maxVirtualDisplays > 0 ? maxVirtualDisplays : (snapshot?.maxVirtualDisplays ?? 0)
        let active = activeVirtualDisplays > 0 ? activeVirtualDisplays : (snapshot?.activeVirtualDisplays ?? 0)
        return virtualDisplayDriver.isReady && (cap == 0 || active < cap)
    }

    /// True if either a virtual display or an unused physical display can start a separate screen.
    package var canStartSeparateScreen: Bool {
        if let explicit = snapshot?.canStartSeparateScreen {
            return explicit
        }
        return canCreateVirtualDisplay || !unusedPhysicalDisplays.isEmpty
    }

    /// Canonical snake_case reason when no separate screen is possible (`ERR-WIRE-06`).
    package var resolvedSeparateScreenReason: String? {
        guard !canStartSeparateScreen else { return nil }
        if let wire = snapshot?.separateScreenReason, !wire.isEmpty {
            return wire
        }
        return resolvedVirtualUnavailableReason ?? "single_display_only"
    }

    /// Truthful primary Play CTA for iOS/iPadOS/tvOS Home, PC Detail, Library & Game Detail (`D-112`).
    package var playCta: ScreenPlayCtaKind {
        if isSelfStreaming {
            return .returnToStream
        }
        if case .cast = snapshot?.videoPlacement {
            return .openCastRemote
        }
        if hasOtherActiveStream {
            return speaksProtocol8 ? .joinStream : .moveScreenHere
        }
        return .play
    }
}
