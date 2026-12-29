// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Additive D-95 live per-stage telemetry snapshot inside `GET / POST /api/screen`
/// (`stream.telemetry`). Every field is leniently decoded for backward compatibility
/// with older Protocol 6 Satellites.
package struct ScreenStreamTelemetryDto: Decodable, Equatable, Sendable {
    package var captureUs: Int
    package var encodeUs: Int
    package var hostQueueUs: Int
    package var networkRttUs: Int
    package var clientDecodeUs: Int
    package var clientPipelineUs: Int
    package var fps: Int
    package var bitrateBps: Int
    package var targetBitrateBps: Int
    package var lossPerMillion: Int?
    package var codec: String?
    package var hdr: String?
    package var displayMode: String?
    package var strategyActive: String?
    package var soundStrategyActive: String?
    package var encoderName: String?
    package var softwareEncoder: Bool?

    package init(
        captureUs: Int = 0,
        encodeUs: Int = 0,
        hostQueueUs: Int = 0,
        networkRttUs: Int = 0,
        clientDecodeUs: Int = 0,
        clientPipelineUs: Int = 0,
        fps: Int = 0,
        bitrateBps: Int = 0,
        targetBitrateBps: Int = 0,
        lossPerMillion: Int? = nil,
        codec: String? = nil,
        hdr: String? = nil,
        displayMode: String? = nil,
        strategyActive: String? = nil,
        soundStrategyActive: String? = nil,
        encoderName: String? = nil,
        softwareEncoder: Bool? = nil
    ) {
        self.captureUs = captureUs
        self.encodeUs = encodeUs
        self.hostQueueUs = hostQueueUs
        self.networkRttUs = networkRttUs
        self.clientDecodeUs = clientDecodeUs
        self.clientPipelineUs = clientPipelineUs
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.targetBitrateBps = targetBitrateBps
        self.lossPerMillion = lossPerMillion
        self.codec = codec
        self.hdr = hdr
        self.displayMode = displayMode
        self.strategyActive = strategyActive
        self.soundStrategyActive = soundStrategyActive
        self.encoderName = encoderName
        self.softwareEncoder = softwareEncoder
    }

    private enum CodingKeys: String, CodingKey {
        case captureUs, encodeUs, hostQueueUs, networkRttUs, clientDecodeUs, clientPipelineUs
        case fps, bitrateBps, targetBitrateBps, lossPerMillion
        case codec, hdr, displayMode, strategyActive, soundStrategyActive, encoderName, softwareEncoder
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        captureUs = try container.decodeIfPresent(Int.self, forKey: .captureUs) ?? 0
        encodeUs = try container.decodeIfPresent(Int.self, forKey: .encodeUs) ?? 0
        hostQueueUs = try container.decodeIfPresent(Int.self, forKey: .hostQueueUs) ?? 0
        networkRttUs = try container.decodeIfPresent(Int.self, forKey: .networkRttUs) ?? 0
        clientDecodeUs = try container.decodeIfPresent(Int.self, forKey: .clientDecodeUs) ?? 0
        clientPipelineUs = try container.decodeIfPresent(Int.self, forKey: .clientPipelineUs) ?? 0
        fps = try container.decodeIfPresent(Int.self, forKey: .fps) ?? 0
        bitrateBps = try container.decodeIfPresent(Int.self, forKey: .bitrateBps) ?? 0
        targetBitrateBps = try container.decodeIfPresent(Int.self, forKey: .targetBitrateBps) ?? 0
        lossPerMillion = try container.decodeIfPresent(Int.self, forKey: .lossPerMillion)
        codec = try nonEmpty(container.decodeIfPresent(String.self, forKey: .codec))
        hdr = try nonEmpty(container.decodeIfPresent(String.self, forKey: .hdr))
        displayMode = try nonEmpty(container.decodeIfPresent(String.self, forKey: .displayMode))
        strategyActive = try nonEmpty(container.decodeIfPresent(String.self, forKey: .strategyActive))
        soundStrategyActive = try nonEmpty(container.decodeIfPresent(String.self, forKey: .soundStrategyActive))
        encoderName = try nonEmpty(container.decodeIfPresent(String.self, forKey: .encoderName))
        softwareEncoder = try container.decodeIfPresent(Bool.self, forKey: .softwareEncoder)
    }
}

// MARK: - Viewer & sparse delta write request (`POST /api/screen`)

package struct ScreenViewerVideoCapability: Encodable, Equatable, Sendable {
    package let codec: String
    package let maxWidth: Int
    package let maxHeight: Int
    package let maxFps: Int
    package let hdr10: Bool
    package let chroma: [String]

    package init(
        codec: String,
        maxWidth: Int,
        maxHeight: Int,
        maxFps: Int,
        hdr10: Bool = false,
        chroma: [String] = ["420"]
    ) {
        self.codec = codec
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.maxFps = maxFps
        self.hdr10 = hdr10
        self.chroma = chroma
    }
}

package struct ScreenViewerDisplay: Encodable, Equatable, Sendable {
    package let width: Int
    package let height: Int
    package let refreshHz: Int
    package let hdr10: Bool
    package let maxLuminanceNits: Int?

    package init(
        width: Int,
        height: Int,
        refreshHz: Int,
        hdr10: Bool = false,
        maxLuminanceNits: Int? = nil
    ) {
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.hdr10 = hdr10
        self.maxLuminanceNits = maxLuminanceNits
    }

    private enum CodingKeys: String, CodingKey {
        case width, height, refreshHz, hdr10, maxLuminanceNits
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encode(refreshHz, forKey: .refreshHz)
        try container.encode(hdr10, forKey: .hdr10)
        if let maxLuminanceNits {
            try container.encode(maxLuminanceNits, forKey: .maxLuminanceNits)
        }
    }
}

package struct ScreenViewerAudioCapability: Encodable, Equatable, Sendable {
    package let codecs: [String]
    package let maxChannels: Int
    package let preferredChannels: Int?

    package init(codecs: [String] = ["opus"], maxChannels: Int = 8, preferredChannels: Int? = nil) {
        self.codecs = codecs
        self.maxChannels = maxChannels
        self.preferredChannels = preferredChannels
    }

    private enum CodingKeys: String, CodingKey {
        case codecs, maxChannels, preferredChannels
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(codecs, forKey: .codecs)
        try container.encode(maxChannels, forKey: .maxChannels)
        if let preferredChannels {
            try container.encode(preferredChannels, forKey: .preferredChannels)
        }
    }
}

package struct ScreenViewerDescription: Encodable, Equatable, Sendable {
    package let port: Int
    package let salt: String
    package let video: [ScreenViewerVideoCapability]
    package let display: ScreenViewerDisplay
    package let audio: ScreenViewerAudioCapability
    package let aead: [String]
    package let link: String
    package let cursor: Bool?
    package let liveCodecSwitch: Bool
    package let liveAudioSwitch: Bool

    package init(
        port: Int,
        salt: String,
        video: [ScreenViewerVideoCapability],
        display: ScreenViewerDisplay,
        audio: ScreenViewerAudioCapability = ScreenViewerAudioCapability(),
        aead: [String],
        link: String = "wifi",
        cursor: Bool? = nil,
        liveCodecSwitch: Bool = true,
        liveAudioSwitch: Bool = true
    ) {
        self.port = port
        self.salt = salt
        self.video = video
        self.display = display
        self.audio = audio
        self.aead = aead
        self.link = link
        self.cursor = cursor
        self.liveCodecSwitch = liveCodecSwitch
        self.liveAudioSwitch = liveAudioSwitch
    }

    private enum CodingKeys: String, CodingKey {
        case port, salt, video, display, audio, aead, link, cursor, liveCodecSwitch, liveAudioSwitch
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(port, forKey: .port)
        try container.encode(salt, forKey: .salt)
        try container.encode(video, forKey: .video)
        try container.encode(display, forKey: .display)
        try container.encode(audio, forKey: .audio)
        try container.encode(aead, forKey: .aead)
        try container.encode(link, forKey: .link)
        if let cursor {
            try container.encode(cursor, forKey: .cursor)
        }
        try container.encode(liveCodecSwitch, forKey: .liveCodecSwitch)
        try container.encode(liveAudioSwitch, forKey: .liveAudioSwitch)
    }
}
