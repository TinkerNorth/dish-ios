// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import DishCore
import Foundation

/// Zero-allocation ITU-R BS.775 surround fold-down helpers (`8 -> 6`, `8 -> 2`,
/// `6 -> 2`), non-blocking producer pause, lock-free health snapshot, and test
/// harnesses for `ScreenAudioPlayer` (`APP-EDGE-08`, `ERR-WIRE-03`, `ERR-WIRE-15`).
package extension ScreenAudioPlayer {
    /// Non-blocking lock-free producer gate close for `@MainActor` and
    /// `ThreadRole.mediaReceive` ahead of a live channel swap (`ERR-WIRE-15`):
    /// never calls `poll()` or `ring.reset()` on the caller thread.
    func pauseProducerNonBlocking() {
        while true {
            let current = producerState.load(ordering: .acquiring)
            switch current {
            case ProducerState.open:
                let (closed, _) = producerState.compareExchange(
                    expected: ProducerState.open,
                    desired: ProducerState.closed,
                    ordering: .sequentiallyConsistent
                )
                if closed {
                    return
                }
            case ProducerState.writing:
                let (marked, _) = producerState.compareExchange(
                    expected: ProducerState.writing,
                    desired: ProducerState.closing,
                    ordering: .sequentiallyConsistent
                )
                if marked {
                    return
                }
            default:
                return
            }
        }
    }

    /// Lock-free health snapshot for 2 Hz UI / diagnostics (zero locks, zero XPC).
    func healthSnapshot() -> AudioHealthMetrics {
        let outCh = hardwareOutputChannels
        let deviceInfo = outputDeviceBox.withValue { box in
            (box?.portName ?? "", box?.maxChannels ?? outCh)
        }
        return AudioHealthMetrics(
            isRunning: running.load(ordering: .acquiring),
            isPlaying: unitPlaying.load(ordering: .acquiring),
            locallyMuted: ring.isLocalMuted,
            channels: activeChannels,
            hardwareOutputChannels: outCh,
            bufferedFrames: ring.bufferedFrames,
            targetDepthFrames: ring.targetDepthFrames,
            underrunFrames: ring.totalUnderrunFrames,
            overrunFrames: ring.totalOverrunFrames,
            hardwareBurstFrames: hardwareBurstFramesWord.load(ordering: .relaxed),
            driftRate: ring.currentDriftRate,
            outputDeviceName: deviceInfo.0,
            hardwareMaxOutputChannels: max(deviceInfo.1, outCh)
        )
    }

    /// Test helper configuring independent input/output channel counts without hardware audio.
    func configureChannelsForTesting(inputChannels: Int, outputChannels: Int) {
        let safeIn = Self.sanitizedChannels(inputChannels)
        let safeOut = Self.sanitizedChannels(outputChannels)
        closeProducer()
        inputChannelsWord.store(safeIn, ordering: .releasing)
        outputChannelsWord.store(safeOut, ordering: .releasing)
        ring.reconfigure(channels: safeOut)
        running.store(true, ordering: .releasing)
        producerState.store(ProducerState.open, ordering: .releasing)
    }

    static func invokeRenderCallbackForTesting(
        ring: AudioRingBuffer,
        frameCount: UInt32,
        bufferList: UnsafeMutablePointer<AudioBufferList>?
    ) -> OSStatus {
        guard let storagePtr = ring.rawStoragePointer else { return kAudioUnitErr_Uninitialized }
        var flags = AudioUnitRenderActionFlags()
        var timestamp = AudioTimeStamp()
        return screenAudioRenderCallback(
            inRefCon: storagePtr,
            ioActionFlags: &flags,
            inTimeStamp: &timestamp,
            inBusNumber: 0,
            inNumberFrames: frameCount,
            ioData: bufferList
        )
    }

    internal func writeDownmixed(
        _ source: UnsafePointer<Float>,
        frameCount: Int,
        inputChannels: Int,
        outputChannels: Int
    ) -> Int {
        guard let scratch = UnsafeMutablePointer<Float>(bitPattern: downmixScratchAddress) else { return 0 }
        var remaining = frameCount
        var offset = 0
        var totalWritten = 0
        while remaining > 0 {
            let chunk = min(remaining, downmixScratchCapacityFrames)
            let srcChunk = source.advanced(by: offset * inputChannels)
            guard AudioChannelLayoutMath.foldDownBS775(
                src: srcChunk,
                dst: scratch,
                frameCount: chunk,
                inputChannels: inputChannels,
                outputChannels: outputChannels
            ) else {
                return totalWritten
            }
            totalWritten += ring.writeInterleavedFloat32(scratch, frameCount: chunk)
            offset += chunk
            remaining -= chunk
        }
        return totalWritten
    }
}
