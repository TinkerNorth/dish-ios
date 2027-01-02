// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation
import Synchronization

/// Lock-free dynamic toggle payload delivered via `Mailbox` to `mediaReceive`
/// when `videoHere` or `audioHere` changes on the same `stream.id`.
final class MediaToggleUpdate: Sendable {
    let videoEnabled: Bool
    let audioEnabled: Bool
    let audioChannels: Int
    let codec: ScreenVideoCodec?
    let videoWidth: Int
    let videoHeight: Int
    let videoFps: Int
    let streamHdr10: Bool
    let chroma444: Bool
    let maxFrameBytes: Int

    init(
        videoEnabled: Bool,
        audioEnabled: Bool,
        audioChannels: Int = AudioRingBuffer.channels,
        codec: ScreenVideoCodec?,
        videoWidth: Int = 0,
        videoHeight: Int = 0,
        videoFps: Int,
        streamHdr10: Bool = false,
        chroma444: Bool = false,
        maxFrameBytes: Int
    ) {
        self.videoEnabled = videoEnabled
        self.audioEnabled = audioEnabled
        self.audioChannels = audioChannels
        self.codec = codec
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
        self.videoFps = videoFps
        self.streamHdr10 = streamHdr10
        self.chroma444 = chroma444
        self.maxFrameBytes = maxFrameBytes
    }
}

/// Immutable initial configuration handed once to the `mediaReceive` thread.
struct MediaLoopConfig: Sendable {
    let streamId: UInt32
    let aead: MediaAead
    let upKey: SymmetricKey
    let downKey: SymmetricKey
    let destination: sockaddr_in
    let codec: ScreenVideoCodec?
    let captureStrategy: String?
    let videoFps: Int
    let streamHdr10: Bool
    let chroma444: Bool
    let maxFrameBytes: Int
    let videoEnabled: Bool
    let audioEnabled: Bool
    let enableAudioHardware: Bool
    let audioChannels: Int
    let reportEveryFrames: Int
    let customVideoSink: VideoFrameSink?

    func withAudioEnabled(_ enabled: Bool) -> MediaLoopConfig {
        MediaLoopConfig(
            streamId: streamId,
            aead: aead,
            upKey: upKey,
            downKey: downKey,
            destination: destination,
            codec: codec,
            captureStrategy: captureStrategy,
            videoFps: videoFps,
            streamHdr10: streamHdr10,
            chroma444: chroma444,
            maxFrameBytes: maxFrameBytes,
            videoEnabled: videoEnabled,
            audioEnabled: enabled,
            enableAudioHardware: enableAudioHardware,
            audioChannels: audioChannels,
            reportEveryFrames: reportEveryFrames,
            customVideoSink: customVideoSink
        )
    }
}

/// Lock-free atomic descriptor metadata published from `GET /api/screen`
/// updates and read by the D-95 telemetry HUD with zero mutexes.
struct ScreenDescriptorAtomics: ~Copyable, Sendable {
    private let codecWord = Atomic<Int64>(0)
    private let displayModeWord = Atomic<Int64>(0)
    private let strategyWord = Atomic<Int64>(0)
    private let soundStrategyWord = Atomic<Int64>(0)
    private let refreshHzWord = Atomic<Int64>(0)
    private let softwareEncoderWord = Atomic<Int64>(0)
    private let streamHdrWord = Atomic<Int64>(0)

    func publish(
        from stream: ScreenStreamDto,
        hostScreen: ServerHostScreenCapabilities?,
        hostSound: ServerHostSoundCapabilities?
    ) {
        let codecStr = stream.video?.codec ?? stream.telemetry?.codec ?? ""
        let displayModeStr = stream.video?.displayMode ?? stream.telemetry?.displayMode
            ?? hostScreen?.strategyActive ?? ""
        let strategyStr = stream.telemetry?.strategyActive ?? hostScreen?.strategyActive
            ?? stream.video?.displayMode ?? ""
        let soundStr = stream.audio?.soundStrategy ?? stream.telemetry?.soundStrategyActive
            ?? hostSound?.strategyActive ?? ""
        let refreshHz = stream.video?.virtualRefreshHz ?? 0
        let swEncoder = stream.telemetry?.softwareEncoder ?? hostScreen?.softwareEncoder ?? false
        let hdr10 = (stream.video?.isHdr10 ?? false) || (stream.telemetry?.hdr == "hdr10")

        codecWord.store(Self.encodeCodecWord(codecStr), ordering: .relaxed)
        displayModeWord.store(Self.encodeStrategyWord(displayModeStr), ordering: .relaxed)
        strategyWord.store(Self.encodeStrategyWord(strategyStr), ordering: .relaxed)
        soundStrategyWord.store(Self.encodeSoundStrategyWord(soundStr), ordering: .relaxed)
        refreshHzWord.store(Int64(max(0, refreshHz)), ordering: .relaxed)
        softwareEncoderWord.store(swEncoder ? 1 : 0, ordering: .relaxed)
        streamHdrWord.store(hdr10 ? 1 : 0, ordering: .releasing)
    }

    func read(encoderName: String?) -> ScreenTelemetryMetadata {
        let streamHdr = streamHdrWord.load(ordering: .acquiring) != 0
        return ScreenTelemetryMetadata(
            codec: Self.decodeCodecWord(codecWord.load(ordering: .relaxed)),
            displayMode: Self.decodeStrategyWord(displayModeWord.load(ordering: .relaxed)),
            strategyActive: Self.decodeStrategyWord(strategyWord.load(ordering: .relaxed)),
            soundStrategyActive: Self.decodeSoundStrategyWord(soundStrategyWord.load(ordering: .relaxed)),
            virtualRefreshHz: Int(refreshHzWord.load(ordering: .relaxed)),
            encoderName: encoderName,
            softwareEncoder: softwareEncoderWord.load(ordering: .relaxed) != 0,
            streamHdr10: streamHdr
        )
    }

    private static func encodeCodecWord(_ raw: String) -> Int64 {
        switch raw {
        case "h264": 1
        case "hevc": 2
        case "av1": 3
        case "pyrowave": 4
        default: 0
        }
    }

    private static func decodeCodecWord(_ word: Int64) -> String {
        switch word {
        case 1: "h264"
        case 2: "hevc"
        case 3: "av1"
        case 4: "pyrowave"
        default: ""
        }
    }

    private static func encodeStrategyWord(_ raw: String) -> Int64 {
        switch raw {
        case "virtual_driver_encode": 1
        case "virtual_capture": 2
        case "physical_mirror": 3
        default: 0
        }
    }

    private static func decodeStrategyWord(_ word: Int64) -> String {
        switch word {
        case 1: "virtual_driver_encode"
        case 2: "virtual_capture"
        case 3: "physical_mirror"
        default: ""
        }
    }

    private static func encodeSoundStrategyWord(_ raw: String) -> Int64 {
        switch raw {
        case "virtual_sink": 1
        case "loopback_shared": 2
        default: 0
        }
    }

    private static func decodeSoundStrategyWord(_ word: Int64) -> String {
        switch word {
        case 1: "virtual_sink"
        case 2: "loopback_shared"
        default: ""
        }
    }
}

/// Lock-free D-95 per-stage telemetry snapshot and descriptor metadata
/// accessors on `ScreenMediaClient`. Zero mutexes on both producer and reader.
package extension ScreenMediaClient {

    func telemetrySnapshot(
        encoderName: String? = nil,
        overrideMetadata: ScreenTelemetryMetadata? = nil
    ) -> ScreenTelemetrySnapshot {
        telemetrySeqlock.read(metadata: overrideMetadata ?? descriptors.read(encoderName: encoderName))
    }

    func publishDescriptorMetadata(
        from stream: ScreenStreamDto,
        hostScreen: ServerHostScreenCapabilities? = nil,
        hostSound: ServerHostSoundCapabilities? = nil
    ) {
        descriptors.publish(from: stream, hostScreen: hostScreen, hostSound: hostSound)
    }

    internal func readDescriptorMetadata(encoderName: String?) -> ScreenTelemetryMetadata {
        descriptors.read(encoderName: encoderName)
    }
}
