// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

// MARK: - Protocol 6 `/api/screen` DTOs (contract §Screen, sound and apps)

/// The PC's current app (`app`: `{ "id", "state": "starting" | "running" }`).
package struct ScreenCurrentAppDto: Decodable, Equatable, Sendable {
    package var id: String
    package var state: String

    package var isStarting: Bool {
        state == "starting"
    }

    package init(id: String = "", state: String = "") {
        self.id = id
        self.state = state
    }

    private enum CodingKeys: String, CodingKey { case id, state }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        state = try container.decodeIfPresent(String.self, forKey: .state) ?? ""
    }
}

/// Where the PC's picture is (`video`).
package struct ScreenVideoLocationDto: Decodable, Equatable, Sendable {
    package var on: String
    package var target: String?
    package var name: String?
    package var sentBy: String?

    package var placement: ScreenVideoPlacement {
        ScreenVideoPlacement.parse(on: on, target: target, name: name, sentBy: sentBy)
    }

    package init(on: String = "none", target: String? = nil, name: String? = nil, sentBy: String? = nil) {
        self.on = on
        self.target = target
        self.name = name
        self.sentBy = sentBy
    }

    private enum CodingKeys: String, CodingKey { case on, target, name, sentBy }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        on = try container.decodeIfPresent(String.self, forKey: .on) ?? "none"
        target = try nonEmpty(container.decodeIfPresent(String.self, forKey: .target))
        name = try nonEmpty(container.decodeIfPresent(String.self, forKey: .name))
        sentBy = try nonEmpty(container.decodeIfPresent(String.self, forKey: .sentBy))
    }
}

/// Where the PC's sound is (`audio`).
package struct ScreenAudioLocationDto: Decodable, Equatable, Sendable {
    package var on: String
    package var route: String?

    package var location: ScreenAudioLocation {
        ScreenAudioLocation.parse(on)
    }

    package var parsedRoute: ScreenAudioRoute? {
        ScreenAudioRoute.parse(route)
    }

    package init(on: String = "none", route: String? = "picture") {
        self.on = on
        self.route = route
    }

    private enum CodingKeys: String, CodingKey { case on, route }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        on = try container.decodeIfPresent(String.self, forKey: .on) ?? "none"
        route = try nonEmpty(container.decodeIfPresent(String.self, forKey: .route))
    }
}

/// Video format inside `stream.video` (with additive D-95 HDR10 & display mode
/// fields and D-103 `chroma` subsampling).
package struct ScreenStreamVideoDto: Decodable, Equatable, Sendable {
    package var codec: String
    package var width: Int
    package var height: Int
    package var fps: Int
    package var hdr: String?
    package var bitDepth: Int?
    package var colorSpace: String?
    package var chroma: String?
    package var displayMode: String?
    package var virtualRefreshHz: Int
    package var cursorChannel: Bool

    package var isHdr10: Bool {
        hdr == "hdr10" || bitDepth == 10 || colorSpace == "bt2020pq"
    }

    package var isChroma444: Bool {
        chroma == "444"
    }

    package init(
        codec: String = "",
        width: Int = 0,
        height: Int = 0,
        fps: Int = 0,
        hdr: String? = nil,
        bitDepth: Int? = nil,
        colorSpace: String? = nil,
        chroma: String? = nil,
        displayMode: String? = nil,
        virtualRefreshHz: Int = 0,
        cursorChannel: Bool = false
    ) {
        self.codec = codec
        self.width = width
        self.height = height
        self.fps = fps
        self.hdr = hdr
        self.bitDepth = bitDepth
        self.colorSpace = colorSpace
        self.chroma = chroma
        self.displayMode = displayMode
        self.virtualRefreshHz = virtualRefreshHz
        self.cursorChannel = cursorChannel
    }

    private enum CodingKeys: String, CodingKey {
        case codec, width, height, fps, hdr, bitDepth, colorSpace, chroma, displayMode, virtualRefreshHz, cursorChannel
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        codec = try container.decodeIfPresent(String.self, forKey: .codec) ?? ""
        width = try container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        fps = try container.decodeIfPresent(Int.self, forKey: .fps) ?? 0
        hdr = try nonEmpty(container.decodeIfPresent(String.self, forKey: .hdr))
        bitDepth = try container.decodeIfPresent(Int.self, forKey: .bitDepth)
        colorSpace = try nonEmpty(container.decodeIfPresent(String.self, forKey: .colorSpace))
        chroma = try nonEmpty(container.decodeIfPresent(String.self, forKey: .chroma))
        displayMode = try nonEmpty(container.decodeIfPresent(String.self, forKey: .displayMode))
        virtualRefreshHz = try container.decodeIfPresent(Int.self, forKey: .virtualRefreshHz) ?? 0
        cursorChannel = try container.decodeIfPresent(Bool.self, forKey: .cursorChannel) ?? false
    }
}

/// Audio format inside `stream.audio` (with additive D-95 `soundStrategy`,
/// D-105 `bitrateKbps`, and Round-3 `capturedChannels` / `recovering` `ERR-WIRE-12`).
package struct ScreenStreamAudioDto: Decodable, Equatable, Sendable {
    package var codec: String
    package var channels: Int
    package var capturedChannels: Int?
    package var sampleRate: Int
    package var frameUs: Int
    package var bitrateKbps: Int?
    package var soundStrategy: String?
    package var soundStrategyLocked: Bool
    package var recovering: Bool
    package var hostSoundPeriodMs: Double?

    package init(
        codec: String = "opus",
        channels: Int = 2,
        capturedChannels: Int? = nil,
        sampleRate: Int = 48000,
        frameUs: Int = 5000,
        bitrateKbps: Int? = nil,
        soundStrategy: String? = nil,
        soundStrategyLocked: Bool = false,
        recovering: Bool = false,
        hostSoundPeriodMs: Double? = nil
    ) {
        self.codec = codec
        self.channels = channels
        self.capturedChannels = capturedChannels
        self.sampleRate = sampleRate
        self.frameUs = frameUs
        self.bitrateKbps = bitrateKbps
        self.soundStrategy = soundStrategy
        self.soundStrategyLocked = soundStrategyLocked
        self.recovering = recovering
        self.hostSoundPeriodMs = hostSoundPeriodMs
    }

    private enum CodingKeys: String, CodingKey {
        case codec, channels, capturedChannels, sampleRate, frameUs, bitrateKbps
        case soundStrategy, soundStrategyLocked, recovering, hostSoundPeriodMs
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        codec = try container.decodeIfPresent(String.self, forKey: .codec) ?? ""
        channels = try container.decodeIfPresent(Int.self, forKey: .channels) ?? 2
        capturedChannels = try container.decodeIfPresent(Int.self, forKey: .capturedChannels)
        sampleRate = try container.decodeIfPresent(Int.self, forKey: .sampleRate) ?? 48000
        frameUs = try container.decodeIfPresent(Int.self, forKey: .frameUs) ?? 5000
        bitrateKbps = try container.decodeIfPresent(Int.self, forKey: .bitrateKbps)
        soundStrategy = try nonEmpty(container.decodeIfPresent(String.self, forKey: .soundStrategy))
        soundStrategyLocked = try container.decodeIfPresent(Bool.self, forKey: .soundStrategyLocked) ?? false
        recovering = try container.decodeIfPresent(Bool.self, forKey: .recovering) ?? false
        hostSoundPeriodMs = try container.decodeIfPresent(Double.self, forKey: .hostSoundPeriodMs)
    }
}

/// Active media-lane offer inside `GET / POST /api/screen`.
package struct ScreenStreamDto: Decodable, Equatable, Sendable {
    package var id: UInt32
    package var port: Int
    package var salt: String
    package var viewerTag: String
    package var aead: String
    package var video: ScreenStreamVideoDto?
    package var audio: ScreenStreamAudioDto?
    package var captureStrategy: String?
    package var reportEveryFrames: Int
    package var maxFrameBytes: Int
    package var telemetry: ScreenStreamTelemetryDto?

    package var parsedAead: MediaAead? {
        MediaAead(rawValue: aead)
    }

    package init(
        id: UInt32 = 0,
        port: Int = ProtocolConstants.defaultScreenPort,
        salt: String = "",
        viewerTag: String = "",
        aead: String = MediaAead.chacha20Poly1305.rawValue,
        video: ScreenStreamVideoDto? = nil,
        audio: ScreenStreamAudioDto? = nil,
        captureStrategy: String? = nil,
        reportEveryFrames: Int = 1,
        maxFrameBytes: Int = ShardPlan.maxFrameBytes,
        telemetry: ScreenStreamTelemetryDto? = nil
    ) {
        self.id = id
        self.port = port
        self.salt = salt
        self.viewerTag = viewerTag
        self.aead = aead
        self.video = video
        self.audio = audio
        self.captureStrategy = captureStrategy
        self.reportEveryFrames = reportEveryFrames
        self.maxFrameBytes = maxFrameBytes
        self.telemetry = telemetry
    }

    private enum CodingKeys: String, CodingKey {
        case id, port, salt, viewerTag, aead, video, audio, captureStrategy, reportEveryFrames, maxFrameBytes, telemetry
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UInt32.self, forKey: .id) ?? 0
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? ProtocolConstants.defaultScreenPort
        salt = try container.decodeIfPresent(String.self, forKey: .salt) ?? ""
        viewerTag = try container.decodeIfPresent(String.self, forKey: .viewerTag) ?? ""
        aead = try container.decodeIfPresent(String.self, forKey: .aead) ?? ""
        video = try container.decodeIfPresent(ScreenStreamVideoDto.self, forKey: .video)
        audio = try container.decodeIfPresent(ScreenStreamAudioDto.self, forKey: .audio)
        captureStrategy = try nonEmpty(container.decodeIfPresent(String.self, forKey: .captureStrategy))
        reportEveryFrames = try max(1, container.decodeIfPresent(Int.self, forKey: .reportEveryFrames) ?? 1)
        maxFrameBytes = try container.decodeIfPresent(Int.self, forKey: .maxFrameBytes) ?? ShardPlan.maxFrameBytes
        telemetry = try container.decodeIfPresent(ScreenStreamTelemetryDto.self, forKey: .telemetry)
    }
}

/// How this device's last viewing ended when not asked for by this device (`ended`).
package struct ScreenEndedDto: Decodable, Equatable, Sendable {
    package var reason: String
    package var what: String
    package var app: String?
    package var epoch: UInt32

    package var parsedReason: ScreenEndReason {
        ScreenEndReason(wireName: reason)
    }

    package var parsedWhat: ScreenEndedKind? {
        ScreenEndedKind.parse(what)
    }

    package init(reason: String = "", what: String = "", app: String? = nil, epoch: UInt32 = 0) {
        self.reason = reason
        self.what = what
        self.app = app
        self.epoch = epoch
    }

    private enum CodingKeys: String, CodingKey { case reason, what, app, epoch }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        reason = try container.decodeIfPresent(String.self, forKey: .reason) ?? ""
        what = try container.decodeIfPresent(String.self, forKey: .what) ?? ""
        app = try nonEmpty(container.decodeIfPresent(String.self, forKey: .app))
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
    }
}

/// Response body of `GET /api/screen`, `POST /api/screen`, and `DELETE /api/screen/apps/{id}`.
package struct ScreenStateResponse: Decodable, Equatable, Sendable, RestStamped {
    package var epoch: UInt32 = 0
    package var apps: [ScreenAppDto] = []
    package var app: ScreenCurrentAppDto?
    package var video = ScreenVideoLocationDto()
    package var audio = ScreenAudioLocationDto()
    package var stream: ScreenStreamDto?
    package var ended: ScreenEndedDto?
    /// Protocol 7 additive fields (`D-99` Game vs Desktop Mode, exit policy, cursor channel).
    package var sessionMode: SessionInputMode?
    package var onGameExit: String?
    package var cursorSeparate = false
    /// Protocol 8 additive multi-stream fields (`D-106`).
    package var multiStream: MultiStreamMetaDto?
    package var capacity: MultiStreamCapacityDto?
    package var virtualDisplayDriver: VirtualDisplayDriverDto?
    package var displays: [HostDisplayDto] = []
    package var roster: [StreamRosterEntryDto] = []
    package var myStreamId: String?
    package var error: String?
    package var code: String?
    package var httpStatus = 0
    package var reachable = false

    package var unauthorized: Bool {
        isTerminalAuthCode(code)
    }

    /// Strict `SCREEN_NOT_GRANTED` check (`MS-IOS-04`): policy 403 (`FORBIDDEN`)
    /// MUST NEVER revoke the device's screen grant!
    package var screenNotGranted: Bool {
        code == ProtocolConstants.authCodeScreenNotGranted
    }

    package init() {}

    private enum CodingKeys: String, CodingKey {
        case epoch, apps, app, video, audio, stream, ended, sessionMode, onGameExit, cursorSeparate
        case multiStream, capacity, displays, streams, roster, streamId, error, code
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
        apps = try container.decodeIfPresent([ScreenAppDto].self, forKey: .apps) ?? []
        app = try container.decodeIfPresent(ScreenCurrentAppDto.self, forKey: .app)
        video = try container.decodeIfPresent(ScreenVideoLocationDto.self, forKey: .video) ?? ScreenVideoLocationDto()
        audio = try container.decodeIfPresent(ScreenAudioLocationDto.self, forKey: .audio) ?? ScreenAudioLocationDto()
        stream = try container.decodeIfPresent(ScreenStreamDto.self, forKey: .stream)
        ended = try container.decodeIfPresent(ScreenEndedDto.self, forKey: .ended)
        let rawMode = try nonEmpty(container.decodeIfPresent(String.self, forKey: .sessionMode))
        sessionMode = SessionInputMode(wireName: rawMode)
        onGameExit = try nonEmpty(container.decodeIfPresent(String.self, forKey: .onGameExit))
        cursorSeparate = try container.decodeIfPresent(Bool.self, forKey: .cursorSeparate) ?? false
        let decodedMeta = try container.decodeIfPresent(MultiStreamMetaDto.self, forKey: .multiStream)
        let decodedCap = try container.decodeIfPresent(MultiStreamCapacityDto.self, forKey: .capacity)
        let topDisplays = try container.decodeIfPresent([HostDisplayDto].self, forKey: .displays) ?? []
        let topRoster = try container.decodeIfPresent([StreamRosterEntryDto].self, forKey: .roster)
        let topStreams = try container.decodeIfPresent([StreamRosterEntryDto].self, forKey: .streams)
        let topStreamId = decodeFlexibleStreamId(from: container, primary: .streamId)
        let resolved = ResolvedMultiStream.resolve(
            meta: decodedMeta,
            capacity: decodedCap,
            topDisplays: topDisplays,
            topRoster: topRoster ?? topStreams,
            topStreamId: topStreamId,
            activeStreamId: stream?.id
        )
        multiStream = resolved.meta
        capacity = resolved.capacity
        displays = resolved.displays
        roster = resolved.roster
        myStreamId = resolved.myStreamId
        error = try nonEmpty(container.decodeIfPresent(String.self, forKey: .error))
        code = try nonEmpty(container.decodeIfPresent(String.self, forKey: .code))
    }
}

// MARK: - Sparse delta write request (`POST /api/screen`)

/// Sparse delta write for `POST /api/screen` (contract M1, `play-states.md`, `D-103`):
/// nil properties are strictly omitted from JSON so stale state is never written back.
/// When `includeAutoResets` is `true` (live mid-stream updates / resets), ALWAYS emits
/// top-level `sessionMode` (`"auto" | "game" | "desktop"`) and explicit reset sentinels
/// inside `quickSettings`, even when resolved settings equal `.defaults`.
package struct ScreenWriteRequest: Encodable, Equatable, Sendable {
    package var app: String?
    package var video: String?
    package var audio: String?
    package var keep: UInt32?
    package var viewer: ScreenViewerDescription?
    package var sessionMode: String?
    package var quickSettingsWire: ScreenQuickSettingsWireDto?

    package init(
        app: String? = nil,
        video: String? = nil,
        audio: String? = nil,
        keep: UInt32? = nil,
        viewer: ScreenViewerDescription? = nil,
        sessionMode: StreamSessionModePreset? = nil,
        quickSettings: StreamQuickSettings? = nil,
        displayWidth: Int = 0,
        displayHeight: Int = 0,
        includeAutoResets: Bool = false
    ) {
        self.app = app
        self.video = video
        self.audio = audio
        self.keep = keep
        self.viewer = viewer
        if includeAutoResets {
            self.sessionMode = (sessionMode ?? quickSettings?.sessionMode ?? .auto).rawValue
        } else if let mode = sessionMode ?? quickSettings?.sessionMode, mode != .auto {
            self.sessionMode = mode.rawValue
        } else {
            self.sessionMode = nil
        }
        if let quickSettings, quickSettings != .defaults || includeAutoResets {
            quickSettingsWire = ScreenQuickSettingsWireDto(
                resolved: quickSettings,
                displayWidth: displayWidth,
                displayHeight: displayHeight,
                includeAutoResets: includeAutoResets
            )
        } else {
            quickSettingsWire = nil
        }
    }

    package init(
        intent: ScreenWriteIntent,
        keep: UInt32? = nil,
        viewer: ScreenViewerDescription? = nil,
        quickSettings: StreamQuickSettings? = nil,
        displayWidth: Int = 0,
        displayHeight: Int = 0,
        includeAutoResets: Bool = false
    ) {
        self.init(
            app: intent.app,
            video: intent.video,
            audio: intent.audio,
            keep: keep,
            viewer: viewer,
            sessionMode: quickSettings?.sessionMode,
            quickSettings: quickSettings,
            displayWidth: displayWidth,
            displayHeight: displayHeight,
            includeAutoResets: includeAutoResets
        )
    }

    private enum CodingKeys: String, CodingKey { case app, video, audio, keep, viewer, sessionMode, quickSettings }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let app {
            try container.encode(app, forKey: .app)
        }
        if let video {
            try container.encode(video, forKey: .video)
        }
        if let audio {
            try container.encode(audio, forKey: .audio)
        }
        if let keep {
            try container.encode(keep, forKey: .keep)
        }
        if let viewer {
            try container.encode(viewer, forKey: .viewer)
        }
        if let sessionMode {
            try container.encode(sessionMode, forKey: .sessionMode)
        }
        if let quickSettingsWire {
            try container.encode(quickSettingsWire, forKey: .quickSettings)
        }
    }
}
