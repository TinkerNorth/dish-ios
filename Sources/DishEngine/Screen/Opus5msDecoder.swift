// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import DishCore
import Foundation

/// Sentinel status returned by `opusDecoderInputProc` once the single packet
/// for this `AudioConverterFillComplexBuffer` call has been consumed.
let opusPacketConsumedStatus: OSStatus = 0x6F70_646E // 'opdn'

/// In-place RFC 7845 Opus/Vorbis -> CoreAudio MPEG channel order remapping
/// executed on the `mediaReceive` decode scratch buffer (ZERO allocations,
/// ZERO work on `ThreadRole.audioRender`).
package enum AudioChannelRemap {
    /// Remaps interleaved Float32 PCM frames from Vorbis/Opus Family 1 channel
    /// layout into Apple CoreAudio `MPEG_5_1_A` (6 ch) or `MPEG_7_1_C` (8 ch).
    /// - 5.1 Vorbis `[FL, FC, FR, RL, RR, LFE]` -> CoreAudio `[FL, FR, FC, LFE, RL, RR]`
    /// - 7.1 Vorbis `[FL, FC, FR, SL, SR, RL, RR, LFE]` -> CoreAudio `[FL, FR, FC, LFE, RL, RR, SL, SR]`
    package static func remapVorbisToCoreAudioInPlace(_ buffer: UnsafeMutablePointer<Float>, frameCount: Int, channels: Int) {
        guard frameCount > 0 else { return }
        if channels == 6 {
            var frame = 0
            while frame < frameCount {
                let base = frame * 6
                let fc = buffer[base + 1]
                let fr = buffer[base + 2]
                let rl = buffer[base + 3]
                let rr = buffer[base + 4]
                let lfe = buffer[base + 5]
                buffer[base + 1] = fr
                buffer[base + 2] = fc
                buffer[base + 3] = lfe
                buffer[base + 4] = rl
                buffer[base + 5] = rr
                frame += 1
            }
        } else if channels == 8 {
            var frame = 0
            while frame < frameCount {
                let base = frame * 8
                let fc = buffer[base + 1]
                let fr = buffer[base + 2]
                let sl = buffer[base + 3]
                let sr = buffer[base + 4]
                let rl = buffer[base + 5]
                let rr = buffer[base + 6]
                let lfe = buffer[base + 7]
                buffer[base + 1] = fr
                buffer[base + 2] = fc
                buffer[base + 3] = lfe
                buffer[base + 4] = rl
                buffer[base + 5] = rr
                buffer[base + 6] = sl
                buffer[base + 7] = sr
                frame += 1
            }
        }
    }
}

/// Single-threaded mutable input box bridged into `AudioConverterFillComplexBuffer`.
/// Owned exclusively by `Opus5msDecoder` on the media receive thread.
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

/// Native Apple `AudioToolbox` (`AudioConverter`) 48 kHz 5 ms (240 frames)
/// Opus decoder supporting stereo (2.0) and surround (5.1/7.1 with in-place
/// Vorbis -> CoreAudio channel remap) plus optional Protocol 7 PCM16 passthrough,
/// with `REDUNDANT` 1-packet loss recovery and zero-allocation steady-state decode.
///
/// Single-threaded ownership: lives exclusively on `ThreadRole.mediaReceive`.
package final class Opus5msDecoder {

    package static let sampleRate: Double = 48000
    package static let channels = 2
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
        head.append(contentsOf: [0x4F, 0x70, 0x75, 0x73, 0x48, 0x65, 0x61, 0x64]) // "OpusHead"
        head.append(1) // version
        head.append(UInt8(channels))
        head.append(contentsOf: [0x00, 0x00]) // pre-skip (0 for raw live stream)
        head.append(contentsOf: [0x80, 0xBB, 0x00, 0x00]) // 48000 Hz LE
        head.append(contentsOf: [0x00, 0x00]) // output gain
        head.append(1) // channel mapping family 1 (Vorbis surround)
        head.append(streams)
        head.append(coupled)
        head.append(contentsOf: map)
        return head
    }

    package let channelCount: Int
    package let converterRemapsOutputLayout: Bool
    private let converter: AudioConverterRef?
    private let multistreamBank: OpusMultistreamBank?
    private let inputState: OpusInputState
    private var pcmScratch: [Float]
    private var hasLastSeq = false
    private var lastSeq: UInt32 = 0

    package private(set) var packetsDecoded: UInt64 = 0
    package private(set) var redundantRecoveries: UInt64 = 0

    package init?(channels: Int = Opus5msDecoder.channels) {
        let supportedChannels = (channels == 6 || channels == 8) ? channels : Self.channels
        channelCount = supportedChannels
        inputState = OpusInputState(channels: supportedChannels)
        pcmScratch = [Float](repeating: 0, count: Self.framesPerPacket * supportedChannels)
        if let created = Self.makeAudioConverter(channels: supportedChannels) {
            converterRemapsOutputLayout = Self.configureSurroundLayout(on: created, channels: supportedChannels)
            converter = created
            multistreamBank = nil
        } else if supportedChannels > 2, let bank = OpusMultistreamBank(channels: supportedChannels) {
            converterRemapsOutputLayout = true
            converter = nil
            multistreamBank = bank
        } else {
            return nil
        }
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

    private static func configureSurroundLayout(on converter: AudioConverterRef, channels: Int) -> Bool {
        guard let cookie = opusHeadMagicCookie(channels: channels) else { return false }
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

    deinit {
        if let converter {
            AudioConverterDispose(converter)
        }
    }

    /// Resets internal decoder state after a multi-packet gap or stream restart.
    package func reset() {
        if let converter {
            AudioConverterReset(converter)
        }
        multistreamBank?.reset()
    }

    /// Resets sequence tracking and decoder state (e.g. when audio re-enables).
    package func resetStream() {
        hasLastSeq = false
        lastSeq = 0
        reset()
    }

    /// Decodes one protocol 6/7 `AUDIO` packet (recovering a single-packet drop
    /// via `REDUNDANT` `previous` payload, or converting `AUDIO_FLAG_PCM16`)
    /// and writes PCM through `player`'s lock-free producer-gated ring write.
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

    /// Zero-allocation hot-path audio packet ingestion directly from decrypted
    /// datagram slices.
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

    /// Decodes one 5 ms Opus packet and pushes the interleaved Float32
    /// frames through `player`'s producer-gated ring write.
    @discardableResult
    package func decode(_ packet: Data, into player: ScreenAudioPlayer) -> Int? {
        packet.withUnsafeBytes { decodeRaw($0, into: player) }
    }

    @discardableResult
    package func decodeRaw(_ packet: UnsafeRawBufferPointer, into player: ScreenAudioPlayer) -> Int? {
        decodeInto(packet) { base, frames in
            _ = player.writeInterleavedFloat32(base, frameCount: frames)
        }
    }

    /// Zero-allocation conversion of Protocol 7 `AUDIO_FLAG_PCM16` (48 kHz S16LE
    /// interleaved PCM) directly into `pcmScratch` and `player`'s lock-free ring.
    @discardableResult
    package func decodePcm16(_ raw: UnsafeRawBufferPointer, into player: ScreenAudioPlayer) -> Int? {
        let bytesPerFrame = channelCount * MemoryLayout<Int16>.size
        guard bytesPerFrame > 0 else { return nil }
        let frameCount = min(raw.count / bytesPerFrame, Self.framesPerPacket)
        guard frameCount > 0, let srcBase = raw.baseAddress else { return nil }
        let sampleCount = frameCount * channelCount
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
            _ = player.writeInterleavedFloat32(dstBase, frameCount: frameCount)
        }
        return frameCount
    }

    /// Decodes one 5 ms Opus packet and pushes the interleaved Float32
    /// frames directly into `ring`.
    @discardableResult
    package func decode(_ packet: Data, into ring: AudioRingBuffer) -> Int? {
        packet.withUnsafeBytes { raw in
            decodeInto(raw) { base, frames in
                _ = ring.writeInterleavedFloat32(base, frameCount: frames)
            }
        }
    }

    private func decodeInto(_ rawIn: UnsafeRawBufferPointer, write: (UnsafePointer<Float>, Int) -> Void) -> Int? {
        guard !rawIn.isEmpty else { return nil }
        if let multistreamBank {
            return decodeViaMultistream(multistreamBank, rawIn: rawIn, write: write)
        }
        guard let converter else { return nil }
        var outputFrames = UInt32(Self.framesPerPacket)
        inputState.packetPointer = rawIn.baseAddress
        inputState.packetByteCount = UInt32(rawIn.count)
        inputState.supplied = false
        defer {
            inputState.packetPointer = nil
            inputState.packetByteCount = 0
        }
        let status = fillConverterBuffer(converter, outputFrames: &outputFrames)
        guard status == noErr || (status == opusPacketConsumedStatus && outputFrames > 0) else {
            return nil
        }
        let decodedCount = Int(outputFrames)
        if decodedCount > 0 {
            pcmScratch.withUnsafeMutableBufferPointer { buf in
                if let base = buf.baseAddress {
                    if channelCount > 2, !converterRemapsOutputLayout {
                        AudioChannelRemap.remapVorbisToCoreAudioInPlace(base, frameCount: decodedCount, channels: channelCount)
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

    private func fillConverterBuffer(_ converter: AudioConverterRef, outputFrames: inout UInt32) -> OSStatus {
        pcmScratch.withUnsafeMutableBytes { rawOut in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channelCount),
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
}
