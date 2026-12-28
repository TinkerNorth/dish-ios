// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

// MARK: - Protocol 8 Multi-Stream & Cast Overlay DTOs

/// Canonical input policy wire values for Protocol 8 multi-stream (`D-106`).
package enum StreamInputPolicyDto: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case interactive
    case gamepadOnly = "gamepad_only"
    case viewOnly = "view_only"

    package init(wireName: String?) {
        switch wireName {
        case "interactive": self = .interactive
        case "gamepad_only": self = .gamepadOnly
        default: self = .viewOnly
        }
    }
}

/// Protocol 8 audio route translation (`with_stream | device_only | pc_only | both | off`).
package enum StreamAudioRouteV8: String, Codable, Equatable, Hashable, Sendable {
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

/// Protocol 8 Chromecast receiver overlay HUD visibility (`POST /api/screen/overlay`).
package enum CastOverlayMode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case off
    case intro
    case pinned
}

/// Join decision chosen by the user when another viewer is already active on a v8 PC.
package enum MultiStreamJoinMode: Equatable, Hashable, Sendable {
    case watchTogether(displayId: String)
    case ownVirtualScreen
    case takeOver
}

/// Server-advertised multi-stream capability metadata inside `GET /api/screen`.
package struct MultiStreamMetaDto: Decodable, Equatable, Sendable {
    package var enabled: Bool
    package var maxConcurrentStreams: Int
    package var maxVirtualDisplays: Int
    package var isAdmin: Bool
    package var panicMuted: Bool

    package init(
        enabled: Bool = false,
        maxConcurrentStreams: Int = 1,
        maxVirtualDisplays: Int = 0,
        isAdmin: Bool = false,
        panicMuted: Bool = false
    ) {
        self.enabled = enabled
        self.maxConcurrentStreams = maxConcurrentStreams
        self.maxVirtualDisplays = maxVirtualDisplays
        self.isAdmin = isAdmin
        self.panicMuted = panicMuted
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, maxConcurrentStreams, maxVirtualDisplays, isAdmin, panicMuted
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        maxConcurrentStreams = try container.decodeIfPresent(Int.self, forKey: .maxConcurrentStreams) ?? 1
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays) ?? 0
        isAdmin = try container.decodeIfPresent(Bool.self, forKey: .isAdmin) ?? false
        panicMuted = try container.decodeIfPresent(Bool.self, forKey: .panicMuted) ?? false
    }
}

/// Live capacity snapshot inside Protocol 8 `GET /api/screen`.
package struct MultiStreamCapacityDto: Decodable, Equatable, Sendable {
    package var activeStreams: Int
    package var maxStreams: Int
    package var activeVirtualDisplays: Int
    package var maxVirtualDisplays: Int

    package var canCreateVirtualDisplay: Bool {
        maxVirtualDisplays > 0 && activeVirtualDisplays < maxVirtualDisplays
    }

    package init(
        activeStreams: Int = 0,
        maxStreams: Int = 1,
        activeVirtualDisplays: Int = 0,
        maxVirtualDisplays: Int = 0
    ) {
        self.activeStreams = activeStreams
        self.maxStreams = maxStreams
        self.activeVirtualDisplays = activeVirtualDisplays
        self.maxVirtualDisplays = maxVirtualDisplays
    }

    private enum CodingKeys: String, CodingKey {
        case activeStreams, maxStreams, activeVirtualDisplays, maxVirtualDisplays
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        activeStreams = try container.decodeIfPresent(Int.self, forKey: .activeStreams) ?? 0
        maxStreams = try container.decodeIfPresent(Int.self, forKey: .maxStreams) ?? 1
        activeVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .activeVirtualDisplays) ?? 0
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays) ?? 0
    }
}

/// One physical or virtual display reported by `GET /api/screen/displays` or `GET /api/screen`.
package struct HostDisplayDto: Decodable, Equatable, Sendable, Identifiable {
    package var id: String
    package var name: String
    package var kind: String
    package var width: Int
    package var height: Int
    package var refreshHz: Int
    package var primary: Bool
    package var ownerDeviceId: String?

    package var isVirtual: Bool {
        kind == "virtual"
    }

    package init(
        id: String = "",
        name: String = "",
        kind: String = "physical",
        width: Int = 0,
        height: Int = 0,
        refreshHz: Int = 60,
        primary: Bool = false,
        ownerDeviceId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.primary = primary
        self.ownerDeviceId = ownerDeviceId
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, width, height, refreshHz, primary, ownerDeviceId
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "physical"
        width = try container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        refreshHz = try container.decodeIfPresent(Int.self, forKey: .refreshHz) ?? 60
        primary = try container.decodeIfPresent(Bool.self, forKey: .primary) ?? false
        ownerDeviceId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .ownerDeviceId))
    }
}

/// One active stream in Protocol 8 `streams[]` or `roster[]`.
package struct StreamRosterEntryDto: Decodable, Equatable, Sendable, Identifiable {
    package var streamId: String
    package var deviceId: String
    package var deviceName: String
    package var displayId: String
    package var appId: String?
    package var inputPolicy: StreamInputPolicyDto
    package var pendingApproval: Bool
    package var isSelf: Bool
    package var isCast: Bool
    package var bitrateKbps: Int?

    package var id: String {
        streamId
    }

    package init(
        streamId: String = "",
        deviceId: String = "",
        deviceName: String = "",
        displayId: String = "",
        appId: String? = nil,
        inputPolicy: StreamInputPolicyDto = .viewOnly,
        pendingApproval: Bool = false,
        isSelf: Bool = false,
        isCast: Bool = false,
        bitrateKbps: Int? = nil
    ) {
        self.streamId = streamId
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.displayId = displayId
        self.appId = appId
        self.inputPolicy = inputPolicy
        self.pendingApproval = pendingApproval
        self.isSelf = isSelf
        self.isCast = isCast
        self.bitrateKbps = bitrateKbps
    }

    private enum CodingKeys: String, CodingKey {
        case streamId, id, deviceId, deviceName, displayId, appId
        case inputPolicy, pendingApproval, isSelf, isCast, bitrateKbps
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let primaryId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .streamId))
        let fallbackId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .id))
        streamId = primaryId ?? fallbackId ?? ""
        deviceId = try container.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        displayId = try container.decodeIfPresent(String.self, forKey: .displayId) ?? ""
        appId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .appId))
        let rawPolicy = try nonEmpty(container.decodeIfPresent(String.self, forKey: .inputPolicy))
        inputPolicy = StreamInputPolicyDto(wireName: rawPolicy)
        pendingApproval = try container.decodeIfPresent(Bool.self, forKey: .pendingApproval) ?? false
        isSelf = try container.decodeIfPresent(Bool.self, forKey: .isSelf) ?? false
        isCast = try container.decodeIfPresent(Bool.self, forKey: .isCast) ?? false
        bitrateKbps = try container.decodeIfPresent(Int.self, forKey: .bitrateKbps)
    }
}

/// `GET /api/screen/displays` response.
package struct ScreenDisplaysResponseDto: Decodable, Equatable, Sendable, RestStamped {
    package var displays: [HostDisplayDto] = []
    package var error: String?
    package var code: String?
    package var httpStatus = 0
    package var reachable = false

    package init() {}

    private enum CodingKeys: String, CodingKey { case displays, error, code }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        displays = try container.decodeIfPresent([HostDisplayDto].self, forKey: .displays) ?? []
        error = try nonEmpty(container.decodeIfPresent(String.self, forKey: .error))
        code = try nonEmpty(container.decodeIfPresent(String.self, forKey: .code))
    }
}

/// `POST /api/screen/streams` request body.
package struct CreateStreamRequestDto: Encodable, Equatable, Sendable {
    package var app: String?
    package var displayMode: String?
    package var displayId: String?
    package var audioRoute: String?
    package var inputPolicy: String?
    package var viewer: ScreenViewerDescription?
    package var quickSettings: ScreenQuickSettingsWireDto?

    package init(
        app: String? = nil,
        displayMode: String? = nil,
        displayId: String? = nil,
        audioRoute: StreamAudioRouteV8? = nil,
        inputPolicy: StreamInputPolicyDto? = nil,
        viewer: ScreenViewerDescription? = nil,
        quickSettings: ScreenQuickSettingsWireDto? = nil
    ) {
        self.app = app
        self.displayMode = displayMode
        self.displayId = displayId
        self.audioRoute = audioRoute?.rawValue
        self.inputPolicy = inputPolicy?.rawValue
        self.viewer = viewer
        self.quickSettings = quickSettings
    }
}

/// `PATCH /api/screen/streams/{id}` sparse delta update body.
package struct PatchStreamRequestDto: Encodable, Equatable, Sendable {
    package var displayId: String?
    package var audioRoute: String?
    package var sessionMode: String?
    package var quickSettings: ScreenQuickSettingsWireDto?

    package init(
        displayId: String? = nil,
        audioRoute: StreamAudioRouteV8? = nil,
        sessionMode: String? = nil,
        quickSettings: ScreenQuickSettingsWireDto? = nil
    ) {
        self.displayId = displayId
        self.audioRoute = audioRoute?.rawValue
        self.sessionMode = sessionMode
        self.quickSettings = quickSettings
    }
}

/// `POST /api/screen/streams/{id}/input-policy` request body.
package struct InputPolicyUpdateRequestDto: Encodable, Equatable, Sendable {
    package var inputPolicy: String

    package init(policy: StreamInputPolicyDto) {
        inputPolicy = policy.rawValue
    }
}

/// `POST /api/screen/roster/panic-mute` request body.
package struct RosterPanicMuteRequestDto: Encodable, Equatable, Sendable {
    package var muted: Bool

    package init(muted: Bool) {
        self.muted = muted
    }
}

/// `POST /api/screen/overlay` request body for Chromecast receiver HUD control.
package struct CastOverlayRequestDto: Encodable, Equatable, Sendable {
    package var overlay: String

    package init(mode: CastOverlayMode) {
        overlay = mode.rawValue
    }
}

/// Native Dish TV pairing hint attached to a Chromecast `CastTargetDto` so
/// clients deduplicate TVs that also run native Dish for Android TV / Apple TV.
package struct NativeDishTargetDto: Decodable, Equatable, Sendable {
    package var deviceId: String
    package var name: String
    package var platform: String?

    package init(deviceId: String = "", name: String = "", platform: String? = nil) {
        self.deviceId = deviceId
        self.name = name
        self.platform = platform
    }

    private enum CodingKeys: String, CodingKey { case deviceId, name, platform }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try container.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        platform = try nonEmpty(container.decodeIfPresent(String.self, forKey: .platform))
    }
}
