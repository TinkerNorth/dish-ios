// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Single-owner zero-allocation audio channel-switch coordination on
/// `ThreadRole.mediaReceive` (`ERR-WIRE-15`, `ERR-WIRE-20`, `APP-EDGE-09`).
extension MediaReceiveRunner {
    func applyAudioToggleUpdate(_ update: MediaToggleUpdate) {
        let sanitized = ScreenAudioPlayer.sanitizedChannels(update.audioChannels)
        let channelsChanged = sanitized != audioChannels
        audioEnabled = update.audioEnabled
        audioChannels = sanitized
        guard audioEnabled else {
            opusDecoder?.resetStream()
            return
        }
        if opusDecoder == nil {
            opusDecoder = Opus5msDecoder(channels: sanitized)
        } else if channelsChanged {
            client.audioPlayer.pauseProducerNonBlocking()
            _ = opusDecoder?.selectChannels(sanitized)
            client.audioPlayer.startAsync(channels: sanitized, enableHardwareOutput: config.enableAudioHardware)
        } else {
            opusDecoder?.resetStream()
        }
    }

    func handleAudioSpanWithSwitch(
        _ span: ScreenWire.AudioSpan,
        primary: UnsafeRawBufferPointer,
        previous: UnsafeRawBufferPointer?,
        arrivalUs: UInt64
    ) {
        frameStore.recordEcho(sendTimeUs: span.sendTimeUs, arrivalUs: arrivalUs)
        guard audioEnabled, let opusDecoder else { return }
        var effectivePrevious = previous
        if let wireCh = ScreenWire.audioChannels(fromFlags: span.flags), wireCh != opusDecoder.channelCount {
            // ERR-WIRE-15 + ERR-WIRE-20: O(1) pre-allocated bank switch, drop cross-channel REDUNDANT,
            // pause producer non-blocking, and asynchronously reconfigure output on control queue.
            client.audioPlayer.pauseProducerNonBlocking()
            if opusDecoder.selectChannels(wireCh) {
                audioChannels = wireCh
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
