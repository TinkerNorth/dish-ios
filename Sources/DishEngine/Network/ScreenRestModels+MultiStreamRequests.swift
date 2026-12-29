// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Normalizes nested live Satellite `multiStream` payloads and legacy top-level
/// fields into unified `ScreenStateResponse` properties.
struct ResolvedMultiStream {
    let meta: MultiStreamMetaDto?
    let capacity: MultiStreamCapacityDto?
    let displays: [HostDisplayDto]
    let roster: [StreamRosterEntryDto]
    let myStreamId: String?

    static func resolve(
        meta: MultiStreamMetaDto?,
        capacity: MultiStreamCapacityDto?,
        topDisplays: [HostDisplayDto],
        topRoster: [StreamRosterEntryDto]?,
        topStreamId: String?,
        activeStreamId: UInt32?
    ) -> ResolvedMultiStream {
        let displays = topDisplays.isEmpty ? (meta?.displays ?? []) : topDisplays
        var roster = topRoster ?? meta?.streams ?? []
        let ownStreamId = topStreamId ?? activeStreamId.flatMap { $0 > 0 ? String($0) : nil }
        markSelfEntries(&roster, ownStreamId: ownStreamId)
        let resolvedSelfId = ownStreamId ?? roster.first(where: \.isSelf)?.streamId
        let resolvedMeta = resolveAdminRole(meta: meta, roster: roster)
        let resolvedCap = capacity ?? resolvedMeta.map {
            MultiStreamCapacityDto(
                activeStreams: roster.count,
                maxStreams: $0.maxConcurrentStreams,
                activeVirtualDisplays: $0.activeVirtualDisplays ?? displays.filter(\.isVirtual).count,
                maxVirtualDisplays: $0.maxVirtualDisplays
            )
        }
        return ResolvedMultiStream(
            meta: resolvedMeta,
            capacity: resolvedCap,
            displays: displays,
            roster: roster,
            myStreamId: resolvedSelfId
        )
    }

    private static func markSelfEntries(_ roster: inout [StreamRosterEntryDto], ownStreamId: String?) {
        guard let ownStreamId else { return }
        for idx in roster.indices where !roster[idx].isSelf && roster[idx].streamId == ownStreamId {
            roster[idx].isSelf = true
        }
    }

    private static func resolveAdminRole(
        meta: MultiStreamMetaDto?,
        roster: [StreamRosterEntryDto]
    ) -> MultiStreamMetaDto? {
        guard var unwrapped = meta, !unwrapped.isAdmin else { return meta }
        if unwrapped.callerRole == "admin" {
            unwrapped.isAdmin = true
            return unwrapped
        }
        let selfRole = roster.first(where: \.isSelf)?.ownerRole
        if selfRole == "admin" {
            unwrapped.isAdmin = true
        } else if selfRole == nil, unwrapped.callerRole != "guest",
                  roster.contains(where: { !$0.deviceId.isEmpty && $0.ownerRole != "guest" })
        {
            unwrapped.isAdmin = true
        }
        return unwrapped
    }
}

/// Full 13-field HTTP 201 Created / PATCH / DELETE / policy reply returned by
/// Protocol 8 `/api/screen/streams*` (`ERR-WIRE-02`, `MS-IOS-01`, `MS-IOS-04`).
package struct MultiStreamActionResponseDto: Decodable, Equatable, Sendable, RestStamped {
    package var ok = false
    package var streamId: String?
    package var streamEntry: StreamRosterEntryDto?
    package var port: Int?
    package var salt: String?
    package var viewerTag: String?
    package var aead: String?
    package var reportEveryFrames: Int?
    package var maxFrameBytes: Int?
    package var audioChannels: Int?
    package var capturedChannels: Int?
    package var displayId: String?
    package var inputPolicy: String?
    package var video: ScreenStreamVideoDto?
    package var fastPath: Int?
    package var panicMutedGuests: Bool?
    package var fallbackAttachDisplayId: String?
    package var maxVirtualDisplays: Int?
    package var installedVersion: String?
    package var bundledVersion: String?
    package var error: String?
    package var code: String?
    package var httpStatus = 0
    package var reachable = false

    package var isSuccess: Bool {
        (200 ... 299).contains(httpStatus) && error == nil
    }

    package var unauthorized: Bool {
        isTerminalAuthCode(code)
    }

    /// Strict `SCREEN_NOT_GRANTED` check (`MS-IOS-04`): policy 403 (`FORBIDDEN`)
    /// MUST NEVER revoke the device's screen grant!
    package var screenNotGranted: Bool {
        code == ProtocolConstants.authCodeScreenNotGranted
    }

    /// Synthesizes a `ScreenStreamDto` media offer directly from a 201 Created
    /// or `fastPath == 3` PATCH reply for zero-RTT UDP media launch (`MS-IOS-01`).
    /// Prefers Satellite's nested `stream.video` descriptor (preserving AV1/H.264/HDR10)
    /// over any legacy top-level `video` object, never fabricating a hardcoded codec.
    package func toScreenStreamDto() -> ScreenStreamDto? {
        guard let rawId = streamId,
              let numericId = UInt32(rawId),
              numericId > 0,
              let port,
              port > 0,
              let salt,
              !salt.isEmpty,
              let viewerTag,
              !viewerTag.isEmpty else { return nil }
        let resolvedVideo = streamEntry?.video ?? video
        let effectiveChannels = audioChannels ?? streamEntry?.audioChannels
        let audioDto: ScreenStreamAudioDto? = if let channels = effectiveChannels, channels > 0 {
            ScreenStreamAudioDto(
                codec: "opus",
                channels: channels,
                capturedChannels: capturedChannels,
                soundStrategy: streamEntry?.soundStrategy
            )
        } else {
            nil
        }
        return ScreenStreamDto(
            id: numericId,
            port: port,
            salt: salt,
            viewerTag: viewerTag,
            aead: aead ?? MediaAead.chacha20Poly1305.rawValue,
            video: resolvedVideo,
            audio: audioDto,
            reportEveryFrames: max(1, reportEveryFrames ?? 1),
            maxFrameBytes: maxFrameBytes ?? ShardPlan.maxFrameBytes
        )
    }

    package init() {}

    private enum CodingKeys: String, CodingKey {
        case ok, streamId, stream, port, salt, viewerTag, aead
        case reportEveryFrames, maxFrameBytes, audioChannels, capturedChannels
        case displayId, inputPolicy, video, fastPath, panicMutedGuests
        case fallbackAttachDisplayId, maxVirtualDisplays, installedVersion, bundledVersion
        case error, code
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        let nestedStream = try container.decodeIfPresent(StreamRosterEntryDto.self, forKey: .stream)
        streamEntry = nestedStream
        let topId = decodeFlexibleStreamId(from: container, primary: .streamId)
        streamId = topId ?? (nestedStream?.streamId.isEmpty == false ? nestedStream?.streamId : nil)
        port = try container.decodeIfPresent(Int.self, forKey: .port)
        salt = try nonEmpty(container.decodeIfPresent(String.self, forKey: .salt))
        viewerTag = Self.decodeViewerTag(from: container)
        aead = try nonEmpty(container.decodeIfPresent(String.self, forKey: .aead))
        reportEveryFrames = try container.decodeIfPresent(Int.self, forKey: .reportEveryFrames)
        maxFrameBytes = try container.decodeIfPresent(Int.self, forKey: .maxFrameBytes)
        audioChannels = try container.decodeIfPresent(Int.self, forKey: .audioChannels)
        capturedChannels = try container.decodeIfPresent(Int.self, forKey: .capturedChannels)
        displayId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .displayId))
        inputPolicy = try nonEmpty(container.decodeIfPresent(String.self, forKey: .inputPolicy))
        video = try container.decodeIfPresent(ScreenStreamVideoDto.self, forKey: .video)
        fastPath = Self.decodeFastPath(from: container)
        panicMutedGuests = try container.decodeIfPresent(Bool.self, forKey: .panicMutedGuests)
        fallbackAttachDisplayId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .fallbackAttachDisplayId))
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays)
        installedVersion = try nonEmpty(container.decodeIfPresent(String.self, forKey: .installedVersion))
        bundledVersion = try nonEmpty(container.decodeIfPresent(String.self, forKey: .bundledVersion))
        error = try nonEmpty(container.decodeIfPresent(String.self, forKey: .error))
        code = try nonEmpty(container.decodeIfPresent(String.self, forKey: .code))
    }

    private static func decodeViewerTag(from container: KeyedDecodingContainer<CodingKeys>) -> String? {
        if let hex = try? nonEmpty(container.decodeIfPresent(String.self, forKey: .viewerTag)) {
            return hex
        }
        if let rawInt = try? container.decodeIfPresent(UInt64.self, forKey: .viewerTag) {
            return String(format: "%016llx", locale: Locale(identifier: "en_US_POSIX"), rawInt)
        }
        return nil
    }

    private static func decodeFastPath(from container: KeyedDecodingContainer<CodingKeys>) -> Int? {
        if let intVal = try? container.decodeIfPresent(Int.self, forKey: .fastPath) {
            return intVal
        }
        if let boolVal = try? container.decodeIfPresent(Bool.self, forKey: .fastPath) {
            return boolVal ? 1 : 0
        }
        return nil
    }
}

/// `POST /api/screen/streams` request body matching `satellite/src/net/screen_json.cpp`.
package struct CreateStreamRequestDto: Encodable, Equatable, Sendable {
    package struct DisplaySourceBody: Encodable, Equatable, Sendable {
        package var mode: String
        package var displayId: String?
        package var width: Int?
        package var height: Int?
        package var refreshHz: Int?
        package var hdr10: Bool?

        package init(
            mode: String,
            displayId: String? = nil,
            width: Int? = nil,
            height: Int? = nil,
            refreshHz: Int? = nil,
            hdr10: Bool? = nil
        ) {
            self.mode = mode
            self.displayId = displayId
            self.width = width
            self.height = height
            self.refreshHz = refreshHz
            self.hdr10 = hdr10
        }
    }

    package struct AudioBody: Encodable, Equatable, Sendable {
        package var route: String?
        package var source: String?
        package var targetPid: Int?
        package var soundStrategy: String?

        package init(
            route: String? = nil,
            source: String? = nil,
            targetPid: Int? = nil,
            soundStrategy: String? = nil
        ) {
            self.route = route
            self.source = source
            self.targetPid = targetPid
            self.soundStrategy = soundStrategy
        }
    }

    package var takeOver: Bool?
    package var app: String?
    package var target: String?
    package var displaySource: DisplaySourceBody?
    package var audio: AudioBody?
    package var inputPolicy: String?
    package var viewer: ScreenViewerDescription?
    package var quickSettings: ScreenQuickSettingsWireDto?

    package init(
        takeOver: Bool? = nil,
        app: String? = nil,
        target: String? = nil,
        displaySource: DisplaySourceBody? = nil,
        audio: AudioBody? = nil,
        inputPolicy: StreamInputPolicyDto? = nil,
        viewer: ScreenViewerDescription? = nil,
        quickSettings: ScreenQuickSettingsWireDto? = nil
    ) {
        self.takeOver = takeOver
        self.app = app
        self.target = target
        self.displaySource = displaySource
        self.audio = audio
        self.inputPolicy = inputPolicy?.rawValue
        self.viewer = viewer
        self.quickSettings = quickSettings
    }
}

/// `PATCH /api/screen/streams/{id}` sparse delta update body matching `screen_json.cpp`.
package struct PatchStreamRequestDto: Encodable, Equatable, Sendable {
    package var displaySource: CreateStreamRequestDto.DisplaySourceBody?
    package var audio: CreateStreamRequestDto.AudioBody?
    package var sessionMode: String?
    package var quickSettings: ScreenQuickSettingsWireDto?

    package init(
        displaySource: CreateStreamRequestDto.DisplaySourceBody? = nil,
        audio: CreateStreamRequestDto.AudioBody? = nil,
        sessionMode: String? = nil,
        quickSettings: ScreenQuickSettingsWireDto? = nil
    ) {
        self.displaySource = displaySource
        self.audio = audio
        self.sessionMode = sessionMode
        self.quickSettings = quickSettings
    }

    package init(displayId: String) {
        displaySource = CreateStreamRequestDto.DisplaySourceBody(mode: "attach", displayId: displayId)
    }

    package init(audioRoute: StreamAudioRouteV8, soundStrategy: String? = nil) {
        audio = CreateStreamRequestDto.AudioBody(route: audioRoute.rawValue, soundStrategy: soundStrategy)
    }

    package init(audioSource: ScreenAudioSourceV8) {
        audio = CreateStreamRequestDto.AudioBody(source: audioSource.rawValue)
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
    package var online: Bool

    package init(deviceId: String = "", name: String = "", platform: String? = nil, online: Bool = true) {
        self.deviceId = deviceId
        self.name = name
        self.platform = platform
        self.online = online
    }

    private enum CodingKeys: String, CodingKey { case deviceId, name, platform, online }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try container.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        platform = try nonEmpty(container.decodeIfPresent(String.self, forKey: .platform))
        online = try container.decodeIfPresent(Bool.self, forKey: .online) ?? true
    }
}
