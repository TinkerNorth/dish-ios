// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import Foundation

/// Sentinel status returned by `opusDecoderInputProc` once the single queued
/// 5 ms Opus packet has been handed to `AudioConverterFillComplexBuffer`.
/// On packet 0, Apple's Opus decoder trims its 2.5 ms (120-sample) CELT
/// algorithmic priming window and asks for a second packet to fill the 240-frame
/// output buffer; returning this sentinel yields the 120 valid frames cleanly,
/// after which every subsequent packet returns `noErr` with 240 frames.
private let opusPacketConsumedStatus: OSStatus = 1_852_797_029 // 'nope'

private final class OpusDecodeInputState {
    var packetPointer: UnsafeRawPointer?
    var packetByteCount: UInt32 = 0
    var supplied = false
    var packetDescription = AudioStreamPacketDescription()
}

private func opusDecoderInputProc(
    _: AudioConverterRef,
    ioNumberDataPackets: UnsafeMutablePointer<UInt32>,
    ioData: UnsafeMutablePointer<AudioBufferList>,
    outDataPacketDescription: UnsafeMutablePointer<UnsafeMutablePointer<AudioStreamPacketDescription>?>?,
    inUserData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inUserData else {
        ioNumberDataPackets.pointee = 0
        return opusPacketConsumedStatus
    }
    let state = Unmanaged<OpusDecodeInputState>.fromOpaque(inUserData).takeUnretainedValue()
    if state.supplied || state.packetPointer == nil || state.packetByteCount == 0 {
        ioNumberDataPackets.pointee = 0
        return opusPacketConsumedStatus
    }
    state.supplied = true
    ioNumberDataPackets.pointee = 1
    state.packetDescription = AudioStreamPacketDescription(
        mStartOffset: 0,
        mVariableFramesInPacket: UInt32(Opus5msDecoder.framesPerPacket),
        mDataByteSize: state.packetByteCount
    )
    ioData.pointee.mNumberBuffers = 1
    ioData.pointee.mBuffers.mNumberChannels = UInt32(Opus5msDecoder.channels)
    ioData.pointee.mBuffers.mDataByteSize = state.packetByteCount
    ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(mutating: state.packetPointer)
    if let outDesc = outDataPacketDescription {
        withUnsafeMutablePointer(to: &state.packetDescription) { ptr in
            outDesc.pointee = ptr
        }
    }
    return noErr
}

/// Native Apple `AudioToolbox` decoder for protocol 6's 48 kHz stereo 5 ms
/// CELT low-delay Opus packets (240 stereo frames per packet).
///
/// Single-threaded ownership: driven exclusively on the media receive thread.
package final class Opus5msDecoder {

    package static let sampleRate: Double = 48000
    package static let channels = 2
    package static let framesPerPacket = 240

    private let converter: AudioConverterRef
    private let inputState = OpusDecodeInputState()
    private var pcmScratch: [Float]

    package init?() {
        var inDesc = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(Self.framesPerPacket),
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(Self.channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var outDesc = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(Self.channels * MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(Self.channels * MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(Self.channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var created: AudioConverterRef?
        let status = AudioConverterNew(&inDesc, &outDesc, &created)
        guard status == noErr, let created else { return nil }
        converter = created
        pcmScratch = [Float](repeating: 0, count: Self.framesPerPacket * Self.channels)
    }

    deinit {
        AudioConverterDispose(converter)
    }

    /// Resets internal decoder state after a multi-packet gap or stream restart.
    package func reset() {
        AudioConverterReset(converter)
    }

    /// Decodes one 5 ms Opus packet and pushes the interleaved Float32 stereo
    /// frames directly into `ring`. Returns the number of decoded stereo frames,
    /// or `nil` if decoding failed.
    @discardableResult
    package func decode(_ packet: Data, into ring: AudioRingBuffer) -> Int? {
        guard !packet.isEmpty else { return nil }
        var outputFrames = UInt32(Self.framesPerPacket)
        let status: OSStatus = packet.withUnsafeBytes { rawIn in
            inputState.packetPointer = rawIn.baseAddress
            inputState.packetByteCount = UInt32(rawIn.count)
            inputState.supplied = false
            defer {
                inputState.packetPointer = nil
                inputState.packetByteCount = 0
            }
            return pcmScratch.withUnsafeMutableBytes { rawOut in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(Self.channels),
                        mDataByteSize: UInt32(rawOut.count),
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
        guard status == noErr || (status == opusPacketConsumedStatus && outputFrames > 0) else {
            return nil
        }
        let decodedCount = Int(outputFrames)
        if decodedCount > 0 {
            pcmScratch.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    ring.writeInterleavedFloat32(base, frameCount: decodedCount)
                }
            }
        }
        return decodedCount
    }
}
