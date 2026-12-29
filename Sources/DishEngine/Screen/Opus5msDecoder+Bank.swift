// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import DishCore
import Foundation

/// Single pre-allocated channel-count decoder slot (`2.0`, `5.1`, or `7.1`)
/// owned inside `Opus5msDecoder` so live mid-stream channel switches on
/// `ThreadRole.mediaReceive` execute in O(1) with ZERO heap allocations (`ERR-WIRE-15`).
final class OpusChannelSlot {
    let channelCount: Int
    let converterRemapsOutputLayout: Bool
    private let converter: AudioConverterRef?
    private let multistreamBank: OpusMultistreamBank?
    private let inputState: OpusInputState

    init?(channels: Int) {
        let supported = (channels == 6 || channels == 8) ? channels : Opus5msDecoder.channels
        channelCount = supported
        inputState = OpusInputState(channels: supported)
        if let created = Opus5msDecoder.makeAudioConverter(channels: supported) {
            converterRemapsOutputLayout = Self.configureSurroundLayout(on: created, channels: supported)
            converter = created
            multistreamBank = nil
        } else if supported > 2, let bank = OpusMultistreamBank(channels: supported) {
            converterRemapsOutputLayout = true
            converter = nil
            multistreamBank = bank
        } else {
            return nil
        }
    }

    deinit {
        if let converter {
            AudioConverterDispose(converter)
        }
    }

    func reset() {
        if let converter {
            AudioConverterReset(converter)
        }
        multistreamBank?.reset()
    }

    func decodeInto(
        _ rawIn: UnsafeRawBufferPointer,
        pcmScratch: inout [Float],
        write: (UnsafePointer<Float>, Int) -> Void
    ) -> Int? {
        guard !rawIn.isEmpty else { return nil }
        if let multistreamBank {
            return decodeViaMultistream(multistreamBank, rawIn: rawIn, pcmScratch: &pcmScratch, write: write)
        }
        guard let converter else { return nil }
        var outputFrames = UInt32(Opus5msDecoder.framesPerPacket)
        inputState.packetPointer = rawIn.baseAddress
        inputState.packetByteCount = UInt32(rawIn.count)
        inputState.supplied = false
        defer {
            inputState.packetPointer = nil
            inputState.packetByteCount = 0
        }
        let status = fillConverterBuffer(converter, pcmScratch: &pcmScratch, outputFrames: &outputFrames)
        guard status == noErr || (status == opusPacketConsumedStatus && outputFrames > 0) else {
            return nil
        }
        let decodedCount = Int(outputFrames)
        if decodedCount > 0 {
            pcmScratch.withUnsafeMutableBufferPointer { buf in
                if let base = buf.baseAddress {
                    if channelCount > 2, !converterRemapsOutputLayout {
                        AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(
                            base,
                            frameCount: decodedCount,
                            channels: channelCount
                        )
                    }
                    write(base, decodedCount)
                }
            }
        }
        return decodedCount
    }

    private func decodeViaMultistream(
        _ bank: OpusMultistreamBank,
        rawIn: UnsafeRawBufferPointer,
        pcmScratch: inout [Float],
        write: (UnsafePointer<Float>, Int) -> Void
    ) -> Int? {
        guard let decodedCount = bank.decode(rawIn, into: &pcmScratch) else { return nil }
        if decodedCount > 0 {
            pcmScratch.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    write(base, decodedCount)
                }
            }
        }
        return decodedCount
    }

    private func fillConverterBuffer(
        _ converter: AudioConverterRef,
        pcmScratch: inout [Float],
        outputFrames: inout UInt32
    ) -> OSStatus {
        let byteCapacity = Opus5msDecoder.framesPerPacket * channelCount * MemoryLayout<Float>.size
        return pcmScratch.withUnsafeMutableBytes { rawOut in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channelCount),
                    mDataByteSize: UInt32(min(byteCapacity, rawOut.count)),
                    mData: rawOut.baseAddress
                )
            )
            return AudioConverterFillComplexBuffer(
                converter,
                opusDecoderInputProc,
                Unmanaged.passUnretained(inputState).toOpaque(),
                &outputFrames,
                &list,
                nil
            )
        }
    }

    private static func configureSurroundLayout(on converter: AudioConverterRef, channels: Int) -> Bool {
        guard let cookie = Opus5msDecoder.opusHeadMagicCookie(channels: channels) else { return false }
        cookie.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                _ = AudioConverterSetProperty(
                    converter,
                    kAudioConverterDecompressionMagicCookie,
                    UInt32(cookie.count),
                    base
                )
            }
        }
        guard let layoutTag = ScreenAudioPlayer.channelLayoutTag(for: channels) else { return false }
        var layout = AudioChannelLayout(
            mChannelLayoutTag: layoutTag,
            mChannelBitmap: AudioChannelBitmap(rawValue: 0),
            mNumberChannelDescriptions: 0,
            mChannelDescriptions: AudioChannelDescription()
        )
        let layoutStatus = AudioConverterSetProperty(
            converter,
            kAudioConverterOutputChannelLayout,
            UInt32(MemoryLayout<AudioChannelLayout>.size),
            &layout
        )
        return layoutStatus == noErr
    }
}
