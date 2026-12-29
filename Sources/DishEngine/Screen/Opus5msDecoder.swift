// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import DishCore
import Foundation

/// Sentinel status returned by `opusDecoderInputProc` once the single packet
/// for this `AudioConverterFillComplexBuffer` call has been consumed.
let opusPacketConsumedStatus: OSStatus = 0x6F70_646E // 'opdn'

/// In-place RFC 7845 Opus/Vorbis -> CoreAudio MPEG channel order remapping
/// delegated to pure `DishCore` `AudioChannelLayoutMath` (`APP-EDGE-07`, `APP-EDGE-12`).
package enum AudioChannelRemap {
    /// Remaps interleaved Float32 PCM frames from Vorbis/Opus Family 1 channel
    /// layout into Apple CoreAudio `MPEG_5_1_A` (6 ch) or `MPEG_7_1_C` (8 ch).
    package static func remapVorbisToCoreAudioInPlace(
        _ buffer: UnsafeMutablePointer<Float>,
        frameCount: Int,
        channels: Int
    ) {
        AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(buffer, frameCount: frameCount, channels: channels)
    }
}

/// Single-threaded mutable input box bridged into `AudioConverterFillComplexBuffer`.
/// Owned exclusively by `Opus5msDecoder` on `ThreadRole.mediaReceive`.
final class OpusInputState {
    var packetPointer: UnsafeRawPointer?
    var packetByteCount: UInt32 = 0
    var channelCount: UInt32 = 2
    var supplied = false
    /// Heap-allocated packet description with a stable address across
    /// `opusDecoderInputProc` and `AudioConverterFillComplexBuffer`.
    let packetDescription: UnsafeMutablePointer<AudioStreamPacketDescription>

    init(channels: Int) {
        channelCount = UInt32(channels)
        packetDescription = .allocate(capacity: 1)
        packetDescription.initialize(to: AudioStreamPacketDescription())
    }

    deinit {
        packetDescription.deinitialize(count: 1)
        packetDescription.deallocate()
    }
}

func opusDecoderInputProc(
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
    let state = Unmanaged<OpusInputState>.fromOpaque(inUserData).takeUnretainedValue()
    guard !state.supplied, let ptr = state.packetPointer, state.packetByteCount > 0 else {
        ioNumberDataPackets.pointee = 0
        return opusPacketConsumedStatus
    }
    state.supplied = true
    state.packetDescription.pointee = AudioStreamPacketDescription(
        mStartOffset: 0,
        mVariableFramesInPacket: UInt32(Opus5msDecoder.framesPerPacket),
        mDataByteSize: state.packetByteCount
    )
    ioNumberDataPackets.pointee = 1
    ioData.pointee.mNumberBuffers = 1
    ioData.pointee.mBuffers.mNumberChannels = state.channelCount
    ioData.pointee.mBuffers.mDataByteSize = state.packetByteCount
    ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(mutating: ptr)
    outDataPacketDescription?.pointee = state.packetDescription
    return noErr
}

/// Native Apple `AudioToolbox` 48 kHz 5 ms (240 frames) Opus & PCM16 decoder
/// with pre-allocated 3-bank `{2.0, 5.1, 7.1}` slots for O(1) zero-allocation
/// mid-stream channel switching (`ERR-WIRE-15`, `ERR-WIRE-20`, `APP-EDGE-07/09/12`).
///
/// Single-threaded ownership: lives exclusively on `ThreadRole.mediaReceive`.
package final class Opus5msDecoder {

    package static let sampleRate: Double = 48000
    package static let channels = 2
    package static let maxChannels = 8
    package static let framesPerPacket = 240 // 5 ms at 48 kHz

    /// Builds an RFC 7845 `OpusHead` decompression magic cookie for multistream
    /// surround Opus (`5.1` 6 ch: 4 streams, 2 coupled, map `[0,4,1,2,3,5]`;
    /// `7.1` 8 ch: 5 streams, 3 coupled, map `[0,6,1,2,3,4,5,7]`).
    package static func opusHeadMagicCookie(channels: Int) -> Data? {
        let streams: UInt8
        let coupled: UInt8
        let map: [UInt8]
        switch channels {
        case 6:
            streams = 4
            coupled = 2
            map = [0, 4, 1, 2, 3, 5]
        case 8:
            streams = 5
            coupled = 3
            map = [0, 6, 1, 2, 3, 4, 5, 7]
        default:
            return nil
        }
        var head = Data(capacity: 21 + map.count)
        head.append(contentsOf: [0x4F, 0x70, 0x75, 0x73, 0x48, 0x65, 0x61, 0x64])
        head.append(1)
        head.append(UInt8(channels))
        head.append(contentsOf: [0x00, 0x00])
        head.append(contentsOf: [0x80, 0xBB, 0x00, 0x00])
        head.append(contentsOf: [0x00, 0x00])
        head.append(1)
        head.append(streams)
        head.append(coupled)
        head.append(contentsOf: map)
        return head
    }

    private let stereoSlot: OpusChannelSlot
    private let surround51Slot: OpusChannelSlot?
    private let surround71Slot: OpusChannelSlot?
    private var activeSlot: OpusChannelSlot
    private var pcmScratch: [Float]
    private var hasLastSeq = false
    private var lastSeq: UInt32 = 0

    package private(set) var packetsDecoded: UInt64 = 0
    package private(set) var redundantRecoveries: UInt64 = 0

    package var channelCount: Int {
        activeSlot.channelCount
    }

    package var converterRemapsOutputLayout: Bool {
        activeSlot.converterRemapsOutputLayout
    }

    package init?(channels: Int = Opus5msDecoder.channels) {
        guard let slot2 = OpusChannelSlot(channels: 2) else { return nil }
        let slot6 = OpusChannelSlot(channels: 6)
        let slot8 = OpusChannelSlot(channels: 8)
        let requested = (channels == 6 || channels == 8) ? channels : Self.channels
        let initialSlot: OpusChannelSlot? = switch requested {
        case 8: slot8
        case 6: slot6
        default: slot2
        }
        guard let initialSlot else { return nil }
        stereoSlot = slot2
        surround51Slot = slot6
        surround71Slot = slot8
        activeSlot = initialSlot
        pcmScratch = [Float](repeating: 0, count: Self.framesPerPacket * Self.maxChannels)
    }

    /// Switches active channel layout in O(1) with ZERO heap allocations (`ERR-WIRE-15`),
    /// resetting sequence tracking so cross-channel `REDUNDANT` payloads are dropped (`ERR-WIRE-20`).
    @discardableResult
    package func selectChannels(_ channels: Int) -> Bool {
        let target: OpusChannelSlot? = switch channels {
        case 8: surround71Slot
        case 6: surround51Slot
        default: stereoSlot
        }
        guard let target else { return false }
        activeSlot = target
        resetStream()
        return true
    }

    static func makeAudioConverter(channels: Int) -> AudioConverterRef? {
        var inDesc = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(Self.framesPerPacket),
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        let bytesPerFrame = UInt32(channels * MemoryLayout<Float>.size)
        var outDesc = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var created: AudioConverterRef?
        let status = AudioConverterNew(&inDesc, &outDesc, &created)
        return status == noErr ? created : nil
    }

    /// Resets internal decoder state after a multi-packet gap or stream restart.
    package func reset() {
        activeSlot.reset()
    }

    /// Resets sequence tracking and decoder state (e.g. when audio re-enables or switches layout).
    package func resetStream() {
        hasLastSeq = false
        lastSeq = 0
        reset()
    }

    /// Decodes one protocol 6/7 `AUDIO` packet (recovering a single-packet drop
    /// via `REDUNDANT` `previous` payload, or converting `AUDIO_FLAG_PCM16`).
    package func ingest(_ packet: MediaAudioPacket, into player: ScreenAudioPlayer) {
        let isPcm16 = (packet.flags & MediaFlags.audioPcm16) != 0
        packet.primary.withUnsafeBytes { primaryRaw in
            if let prev = packet.previous {
                prev.withUnsafeBytes { prevRaw in
                    ingest(seq: packet.seq, primary: primaryRaw, previous: prevRaw, isPcm16: isPcm16, into: player)
                }
            } else {
                ingest(seq: packet.seq, primary: primaryRaw, previous: nil, isPcm16: isPcm16, into: player)
            }
        }
    }

    /// Zero-allocation hot-path audio packet ingestion directly from decrypted datagram slices.
    package func ingest(
        seq: UInt32,
        primary: UnsafeRawBufferPointer,
        previous: UnsafeRawBufferPointer?,
        isPcm16: Bool = false,
        into player: ScreenAudioPlayer
    ) {
        guard player.isRunning else { return }
        if hasLastSeq {
            let delta = seq &- lastSeq
            if delta == 0 || delta >= 0x8000_0000 {
                return
            }
            if delta == 2, let previous, !previous.isEmpty {
                let recovered = isPcm16 ? decodePcm16(previous, into: player) : decodeRaw(previous, into: player)
                if recovered != nil {
                    packetsDecoded += 1
                    redundantRecoveries += 1
                }
            } else if delta > 2 {
                reset()
            }
        }
        hasLastSeq = true
        lastSeq = seq
        let decoded = isPcm16 ? decodePcm16(primary, into: player) : decodeRaw(primary, into: player)
        if decoded != nil {
            packetsDecoded += 1
        }
    }

    /// Decodes one 5 ms Opus packet and pushes the interleaved Float32 frames into `player`.
    @discardableResult
    package func decode(_ packet: Data, into player: ScreenAudioPlayer) -> Int? {
        packet.withUnsafeBytes { decodeRaw($0, into: player) }
    }

    @discardableResult
    package func decodeRaw(_ packet: UnsafeRawBufferPointer, into player: ScreenAudioPlayer) -> Int? {
        let ch = channelCount
        return activeSlot.decodeInto(packet, pcmScratch: &pcmScratch) { base, frames in
            _ = player.writeInterleavedFloat32(base, frameCount: frames, inputChannels: ch)
        }
    }

    /// Zero-allocation conversion of Protocol 7 `AUDIO_FLAG_PCM16` (48 kHz S16LE
    /// interleaved Vorbis PCM) directly into `pcmScratch`, remapping surround
    /// channels to CoreAudio order before writing to `player` (`ERR-WIRE-02`, `APP-EDGE-12`).
    @discardableResult
    package func decodePcm16(_ raw: UnsafeRawBufferPointer, into player: ScreenAudioPlayer) -> Int? {
        let ch = channelCount
        let bytesPerFrame = ch * MemoryLayout<Int16>.size
        guard bytesPerFrame > 0 else { return nil }
        let frameCount = min(raw.count / bytesPerFrame, Self.framesPerPacket)
        guard frameCount > 0, let srcBase = raw.baseAddress else { return nil }
        let sampleCount = frameCount * ch
        let scale: Float = 1.0 / 32768.0
        pcmScratch.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            let src16 = srcBase.assumingMemoryBound(to: UInt8.self)
            var idx = 0
            while idx < sampleCount {
                let lo = UInt16(src16[idx * 2])
                let hi = UInt16(src16[idx * 2 + 1]) << 8
                dstBase[idx] = Float(Int16(bitPattern: lo | hi)) * scale
                idx += 1
            }
            if ch > 2 {
                AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(dstBase, frameCount: frameCount, channels: ch)
            }
            _ = player.writeInterleavedFloat32(dstBase, frameCount: frameCount, inputChannels: ch)
        }
        return frameCount
    }

    /// Decodes one 5 ms Opus packet and pushes the interleaved Float32 frames into `ring`.
    @discardableResult
    package func decode(_ packet: Data, into ring: AudioRingBuffer) -> Int? {
        packet.withUnsafeBytes { raw in
            activeSlot.decodeInto(raw, pcmScratch: &pcmScratch) { base, frames in
                _ = ring.writeInterleavedFloat32(base, frameCount: frames)
            }
        }
    }
}
