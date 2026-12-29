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
/// Matches live Satellite `screen_json.cpp` (`maxStreams`, `maxCastLanes`,
/// `maxVirtualDisplays`, `activeVirtualDisplays`, `panicMutedGuests`, nested
/// `streams[]` & `displays[]`) while retaining legacy fallback keys.
package struct MultiStreamMetaDto: Decodable, Equatable, Sendable {
    package var enabled: Bool
    package var maxConcurrentStreams: Int
    package var maxCastLanes: Int
    package var maxVirtualDisplays: Int
    package var activeVirtualDisplays: Int?
    package var isAdmin: Bool
    package var panicMuted: Bool
    package var streams: [StreamRosterEntryDto]
    package var displays: [HostDisplayDto]

    package init(
        enabled: Bool = false,
        maxConcurrentStreams: Int = 1,
        maxCastLanes: Int = 0,
        maxVirtualDisplays: Int = 0,
        activeVirtualDisplays: Int? = nil,
        isAdmin: Bool = false,
        panicMuted: Bool = false,
        streams: [StreamRosterEntryDto] = [],
        displays: [HostDisplayDto] = []
    ) {
        self.enabled = enabled
        self.maxConcurrentStreams = maxConcurrentStreams
        self.maxCastLanes = maxCastLanes
        self.maxVirtualDisplays = maxVirtualDisplays
        self.activeVirtualDisplays = activeVirtualDisplays
        self.isAdmin = isAdmin
        self.panicMuted = panicMuted
        self.streams = streams
        self.displays = displays
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, maxStreams, maxConcurrentStreams, maxCastLanes
        case maxVirtualDisplays, activeVirtualDisplays, isAdmin
        case panicMuted, panicMutedGuests, streams, displays
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let maxS = try container.decodeIfPresent(Int.self, forKey: .maxStreams)
            ?? container.decodeIfPresent(Int.self, forKey: .maxConcurrentStreams)
            ?? 1
        maxConcurrentStreams = maxS
        maxCastLanes = try container.decodeIfPresent(Int.self, forKey: .maxCastLanes) ?? 0
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays) ?? 0
        activeVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .activeVirtualDisplays)
        let explicitEnabled = try container.decodeIfPresent(Bool.self, forKey: .enabled)
        enabled = explicitEnabled ?? (maxS > 1 || maxVirtualDisplays > 0)
        isAdmin = try container.decodeIfPresent(Bool.self, forKey: .isAdmin) ?? false
        panicMuted = try container.decodeIfPresent(Bool.self, forKey: .panicMutedGuests)
            ?? container.decodeIfPresent(Bool.self, forKey: .panicMuted)
            ?? false
        streams = try container.decodeIfPresent([StreamRosterEntryDto].self, forKey: .streams) ?? []
        displays = try container.decodeIfPresent([HostDisplayDto].self, forKey: .displays) ?? []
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
    package var hdr10: Bool
    package var primary: Bool
    package var attachCount: Int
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
        hdr10: Bool = false,
        primary: Bool = false,
        attachCount: Int = 0,
        ownerDeviceId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.hdr10 = hdr10
        self.primary = primary
        self.attachCount = attachCount
        self.ownerDeviceId = ownerDeviceId
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, label, friendlyName, kind, width, height, refreshHz, hdr10, primary, attachCount, ownerDeviceId
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        let friendly = try nonEmpty(container.decodeIfPresent(String.self, forKey: .friendlyName))
        let label = try nonEmpty(container.decodeIfPresent(String.self, forKey: .label))
        let rawName = try nonEmpty(container.decodeIfPresent(String.self, forKey: .name))
        name = friendly ?? label ?? rawName ?? ""
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "physical"
        width = try container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        refreshHz = try container.decodeIfPresent(Int.self, forKey: .refreshHz) ?? 60
        hdr10 = try container.decodeIfPresent(Bool.self, forKey: .hdr10) ?? false
        primary = try container.decodeIfPresent(Bool.self, forKey: .primary) ?? false
        attachCount = try container.decodeIfPresent(Int.self, forKey: .attachCount) ?? 0
        ownerDeviceId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .ownerDeviceId))
    }
}

/// One active stream in Protocol 8 `multiStream.streams[]` or `roster[]`.
package struct StreamRosterEntryDto: Decodable, Equatable, Sendable, Identifiable {
    package var streamId: String
    package var deviceId: String
    package var deviceName: String
    package var displayId: String
    package var displayKind: String?
    package var appId: String?
    package var ownerRole: String?
    package var transport: String?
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
        displayKind: String? = nil,
        appId: String? = nil,
        ownerRole: String? = nil,
        transport: String? = nil,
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
        self.displayKind = displayKind
        self.appId = appId
        self.ownerRole = ownerRole
        self.transport = transport
        self.inputPolicy = inputPolicy
        self.pendingApproval = pendingApproval
        self.isSelf = isSelf
        self.isCast = isCast
        self.bitrateKbps = bitrateKbps
    }

    private enum CodingKeys: String, CodingKey {
        case streamId, id, deviceId, deviceName, displayId, displaySourceId, displayKind
        case appId, ownerRole, transport, inputPolicy, pendingApproval, isSelf, isCast, bitrateKbps
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        streamId = decodeFlexibleStreamId(from: container, primary: .streamId, fallback: .id) ?? ""
        deviceId = try container.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        let sourceId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .displaySourceId))
        let legacyDisplayId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .displayId))
        displayId = sourceId ?? legacyDisplayId ?? ""
        displayKind = try nonEmpty(container.decodeIfPresent(String.self, forKey: .displayKind))
        appId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .appId))
        ownerRole = try nonEmpty(container.decodeIfPresent(String.self, forKey: .ownerRole))
        transport = try nonEmpty(container.decodeIfPresent(String.self, forKey: .transport))
        let rawPolicy = try nonEmpty(container.decodeIfPresent(String.self, forKey: .inputPolicy))
        inputPolicy = StreamInputPolicyDto(wireName: rawPolicy)
        pendingApproval = try container.decodeIfPresent(Bool.self, forKey: .pendingApproval) ?? false
        isSelf = try container.decodeIfPresent(Bool.self, forKey: .isSelf) ?? false
        let explicitCast = try container.decodeIfPresent(Bool.self, forKey: .isCast)
        isCast = explicitCast ?? (transport == "cast_webrtc")
        bitrateKbps = try container.decodeIfPresent(Int.self, forKey: .bitrateKbps)
    }
}

/// Decodes a Protocol 8 stream identifier whether emitted as a `uint32_t` integer
/// (live Satellite) or a string.
func decodeFlexibleStreamId<K: CodingKey>(
    from container: KeyedDecodingContainer<K>,
    primary: K,
    fallback: K? = nil
) -> String? {
    if let intId = try? container.decodeIfPresent(UInt32.self, forKey: primary) {
        return String(intId)
    }
    if let strId = try? nonEmpty(container.decodeIfPresent(String.self, forKey: primary)) {
        return strId
    }
    if let fallback {
        if let intId = try? container.decodeIfPresent(UInt32.self, forKey: fallback) {
            return String(intId)
        }
        if let strId = try? nonEmpty(container.decodeIfPresent(String.self, forKey: fallback)) {
            return strId
        }
    }
    return nil
}

/// `GET /api/screen/displays` response.
package struct ScreenDisplaysResponseDto: Decodable, Equatable, Sendable, RestStamped {
    package var epoch: UInt32 = 0
    package var maxVirtualDisplays = 0
    package var activeVirtualDisplays = 0
    package var virtualDisplayDriver: String?
    package var displays: [HostDisplayDto] = []
    package var error: String?
    package var code: String?
    package var httpStatus = 0
    package var reachable = false

    package init() {}

    private enum CodingKeys: String, CodingKey {
        case epoch, maxVirtualDisplays, activeVirtualDisplays, virtualDisplayDriver, displays, error, code
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays) ?? 0
        activeVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .activeVirtualDisplays) ?? 0
        virtualDisplayDriver = try nonEmpty(container.decodeIfPresent(String.self, forKey: .virtualDisplayDriver))
        displays = try container.decodeIfPresent([HostDisplayDto].self, forKey: .displays) ?? []
        error = try nonEmpty(container.decodeIfPresent(String.self, forKey: .error))
        code = try nonEmpty(container.decodeIfPresent(String.self, forKey: .code))
    }
}

