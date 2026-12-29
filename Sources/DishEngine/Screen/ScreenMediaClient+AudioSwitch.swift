// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

package extension ScreenMediaClient {
    /// Routes live audio channel / enable updates strictly through `mediaUpdateMailbox`
    /// so `MediaReceiveRunner` remains the single owner of Opus bank switching and
    /// `ScreenAudioPlayer` restarts (zero `@MainActor` restart races, `B3`).
    func updateAudioChannelsAsync(_ channels: Int, audioEnabled: Bool) {
        let sanitized = ScreenAudioPlayer.sanitizedChannels(channels)
        lifecycle.withLock { state in
            guard !state.closed, state.activeStreamId != nil else { return }
            state.activeAudioEnabled = audioEnabled
            state.activeAudioChannels = sanitized
            mediaUpdateMailbox.post(MediaToggleUpdate(
                videoEnabled: state.activeVideoEnabled,
                audioEnabled: audioEnabled,
                audioChannels: sanitized,
                codec: state.activeCodec,
                videoWidth: state.activeVideoWidth,
                videoHeight: state.activeVideoHeight,
                videoFps: state.activeVideoFps,
                streamHdr10: state.activeStreamHdr10,
                chroma444: state.activeChroma == "444",
                maxFrameBytes: ShardPlan.maxFrameBytes
            ))
            signalWakeUnchecked()
        }
    }
}

/// Single-owner zero-allocation audio channel-switch coordination on
/// `ThreadRole.mediaReceive` (`ERR-WIRE-15`, `ERR-WIRE-20`, `APP-EDGE-09`).
extension MediaReceiveRunner {
    func applyAudioToggleUpdate(_ update: MediaToggleUpdate) {
        let result = Self.reconcileAudioToggle(
            audioEnabled: update.audioEnabled,
            targetChannels: update.audioChannels,
            currentChannels: wire.audioChannels,
            decoder: &pipeline.opusDecoder,
            audioPlayer: client.audioPlayer,
            enableAudioHardware: config.enableAudioHardware
        )
        wire.audioEnabled = result.audioEnabled
        wire.audioChannels = result.audioChannels
    }

    /// Pure single-owner channel-switch reconciler shared by `MediaReceiveRunner`
    /// and deterministic regression tests. Guarantees `audioPlayer` is ALWAYS
    /// restarted when channels differ OR the producer was paused (preventing
    /// permanent silence after rapid `2 -> 8 -> 2` overwrites or in-band races).
    static func reconcileAudioToggle(
        audioEnabled: Bool,
        targetChannels: Int,
        currentChannels: Int,
        decoder: inout Opus5msDecoder?,
        audioPlayer: ScreenAudioPlayer,
        enableAudioHardware: Bool
    ) -> (audioEnabled: Bool, audioChannels: Int) {
        let sanitized = ScreenAudioPlayer.sanitizedChannels(targetChannels)
        let channelsChanged = sanitized != currentChannels
        guard audioEnabled else {
            decoder?.resetStream()
            if audioPlayer.isRunning {
                audioPlayer.pauseProducerNonBlocking()
                audioPlayer.stopAsync()
            }
            return (false, sanitized)
        }
        let needsPlayerRestart = channelsChanged
            || audioPlayer.activeChannels != sanitized
            || audioPlayer.isProducerPaused
            || !audioPlayer.isRunning
        if decoder == nil {
            decoder = Opus5msDecoder(channels: sanitized)
            if needsPlayerRestart {
                audioPlayer.startAsync(channels: sanitized, enableHardwareOutput: enableAudioHardware)
            }
        } else if needsPlayerRestart {
            audioPlayer.pauseProducerNonBlocking()
            if channelsChanged {
                _ = decoder?.selectChannels(sanitized)
            } else {
                decoder?.resetStream()
            }
            audioPlayer.startAsync(channels: sanitized, enableHardwareOutput: enableAudioHardware)
        } else {
            decoder?.resetStream()
        }
        return (true, sanitized)
    }

    func handleAudioSpanWithSwitch(
        _ span: ScreenWire.AudioSpan,
        primary: UnsafeRawBufferPointer,
        previous: UnsafeRawBufferPointer?,
        arrivalUs: UInt64
    ) {
        pipeline.frameStore.recordEcho(sendTimeUs: span.sendTimeUs, arrivalUs: arrivalUs)
        guard wire.audioEnabled, let opusDecoder = pipeline.opusDecoder else { return }
        var effectivePrevious = previous
        if let wireCh = ScreenWire.audioChannels(fromFlags: span.flags), wireCh != opusDecoder.channelCount {
            // ERR-WIRE-15 + ERR-WIRE-20: O(1) pre-allocated bank switch, drop cross-channel REDUNDANT,
            // pause producer non-blocking, and asynchronously reconfigure output on control queue.
            client.audioPlayer.pauseProducerNonBlocking()
            if opusDecoder.selectChannels(wireCh) {
                wire.audioChannels = wireCh
                effectivePrevious = nil
                client.audioPlayer.startAsync(channels: wireCh, enableHardwareOutput: config.enableAudioHardware)
            }
        }
        let isPcm16 = (span.flags & MediaFlags.audioPcm16) != 0
        opusDecoder.ingest(
            seq: span.seq,
            primary: primary,
            previous: effectivePrevious,
            isPcm16: isPcm16,
            into: client.audioPlayer
        )
    }
}
