// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import Foundation

/// Clean-room RFC 6716 Appendix B + RFC 7845 multistream Opus decoder bank
/// backed by standard 1-ch/2-ch Apple `AudioToolbox` `AudioConverterRef`
/// elementary decoders. Used automatically whenever the host runtime's
/// in-process `kAudioFormatOpus` converter only accepts 1–2 channels,
/// outputting interleaved Float32 directly in CoreAudio `MPEG_5_1_A` (6 ch)
/// or `MPEG_7_1_C` (8 ch) order with zero steady-state heap allocations.
final class OpusMultistreamBank {
    private struct ElementaryStream {
        let converter: AudioConverterRef
        let inputState: OpusInputState
        let streamChannels: Int
        let coreAudioDest0: Int
        let coreAudioDest1: Int
    }

    private let outputChannels: Int
    private let streams: [ElementaryStream]
    private var packetScratch: [UInt8]
    private var streamPcmScratch: [Float]

    init?(channels: Int) {
        let layout: [(Int, Int, Int)]
        switch channels {
        case 6:
            // RFC 7845 5.1 (streams=4, coupled=2, map=[0,4,1,2,3,5]) -> MPEG_5_1_A [FL, FR, FC, LFE, RL, RR]
            layout = [(2, 0, 1), (2, 4, 5), (1, 2, -1), (1, 3, -1)]
        case 8:
            // RFC 7845 7.1 (streams=5, coupled=3, map=[0,6,1,2,3,4,5,7]) -> MPEG_7_1_C [FL, FR, FC, LFE, RL, RR, SL, SR]
            layout = [(2, 0, 1), (2, 6, 7), (2, 4, 5), (1, 2, -1), (1, 3, -1)]
        default:
            return nil
        }
        var built: [ElementaryStream] = []
        built.reserveCapacity(layout.count)
        for (chCount, dst0, dst1) in layout {
            guard let conv = Opus5msDecoder.makeAudioConverter(channels: chCount) else {
                for existing in built {
                    AudioConverterDispose(existing.converter)
                }
                return nil
            }
            built.append(ElementaryStream(
                converter: conv,
                inputState: OpusInputState(channels: chCount),
                streamChannels: chCount,
                coreAudioDest0: dst0,
                coreAudioDest1: dst1
            ))
        }
        outputChannels = channels
        streams = built
        packetScratch = [UInt8](repeating: 0, count: 2048)
        streamPcmScratch = [Float](repeating: 0, count: Opus5msDecoder.framesPerPacket * 2)
    }

    deinit {
        for stream in streams {
            AudioConverterDispose(stream.converter)
        }
    }

    func reset() {
        for stream in streams {
            AudioConverterReset(stream.converter)
        }
    }

    /// Decodes one RFC 7845 multistream Opus packet into `outputPcm` in
    /// CoreAudio `MPEG_5_1_A` / `MPEG_7_1_C` interleaved order.
    func decode(_ rawIn: UnsafeRawBufferPointer, into outputPcm: inout [Float]) -> Int? {
        var offset = 0
        var decodedFrames = 0
        for idx in streams.indices {
            let isLast = (idx == streams.count - 1)
            let stream = streams[idx]
            let packetLen: Int?
            if isLast {
                let remaining = rawIn.count - offset
                guard remaining > 0 else { return nil }
                packetLen = copySlice(from: rawIn, range: offset ..< rawIn.count, at: 0)
                offset = rawIn.count
            } else {
                packetLen = Self.extractSelfDelimitedPacket(rawIn, offset: &offset, into: &packetScratch)
            }
            guard let packetLen, packetLen > 0, let frames = decodeElementary(stream, packetLength: packetLen) else { return nil }
            if idx == 0 {
                decodedFrames = frames
                let totalSamples = decodedFrames * outputChannels
                if totalSamples <= outputPcm.count {
                    for sIdx in 0 ..< totalSamples {
                        outputPcm[sIdx] = 0
                    }
                }
            }
            let copyFrames = min(frames, decodedFrames)
            scatter(stream: stream, frames: copyFrames, into: &outputPcm)
        }
        return decodedFrames
    }

    private func decodeElementary(_ stream: ElementaryStream, packetLength: Int) -> Int? {
        var outFrames = UInt32(Opus5msDecoder.framesPerPacket)
        let status: OSStatus = packetScratch.withUnsafeBytes { rawIn in
            stream.inputState.packetPointer = rawIn.baseAddress
            stream.inputState.packetByteCount = UInt32(packetLength)
            stream.inputState.supplied = false
            defer {
                stream.inputState.packetPointer = nil
                stream.inputState.packetByteCount = 0
            }
            return streamPcmScratch.withUnsafeMutableBytes { rawOut in
                let byteSize = UInt32(Opus5msDecoder.framesPerPacket * stream.streamChannels * MemoryLayout<Float>.size)
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(stream.streamChannels),
                        mDataByteSize: byteSize,
                        mData: rawOut.baseAddress
                    )
                )
                return AudioConverterFillComplexBuffer(
                    stream.converter,
                    opusDecoderInputProc,
                    Unmanaged.passUnretained(stream.inputState).toOpaque(),
                    &outFrames,
                    &list,
                    nil
                )
            }
        }
        guard status == noErr || (status == opusPacketConsumedStatus && outFrames > 0) else {
            return nil
        }
        return Int(outFrames)
    }

    private func scatter(stream: ElementaryStream, frames: Int, into outputPcm: inout [Float]) {
        guard frames > 0 else { return }
        if stream.streamChannels == 2 {
            let dst0 = stream.coreAudioDest0
            let dst1 = stream.coreAudioDest1
            for frame in 0 ..< frames {
                outputPcm[frame * outputChannels + dst0] = streamPcmScratch[frame * 2]
                outputPcm[frame * outputChannels + dst1] = streamPcmScratch[frame * 2 + 1]
            }
        } else {
            let dst0 = stream.coreAudioDest0
            for frame in 0 ..< frames {
                outputPcm[frame * outputChannels + dst0] = streamPcmScratch[frame]
            }
        }
    }

    private func copySlice(from raw: UnsafeRawBufferPointer, range: Range<Int>, at dstStart: Int) -> Int? {
        let count = range.count
        guard count > 0, dstStart + count <= packetScratch.count, let srcBase = raw.baseAddress else { return nil }
        packetScratch.withUnsafeMutableBytes { dst in
            guard let dstBase = dst.baseAddress else { return }
            dstBase.advanced(by: dstStart).copyMemory(from: srcBase.advanced(by: range.lowerBound), byteCount: count)
        }
        return dstStart + count
    }

    /// Parses one RFC 6716 Appendix B self-delimited Opus packet starting at
    /// `offset`, strips its self-delimiting length code into `dst`, and advances
    /// `offset` to the next elementary stream.
    static func extractSelfDelimitedPacket(
        _ raw: UnsafeRawBufferPointer,
        offset: inout Int,
        into dst: inout [UInt8]
    ) -> Int? {
        guard offset < raw.count else { return nil }
        let start = offset
        let toc = raw[offset]
        var pos = offset + 1
        switch toc & 0x03 {
        case 0:
            guard let frameLen = readOpusFrameLength(raw, pos: &pos), pos + frameLen <= raw.count else { return nil }
            let total = 1 + frameLen
            guard total <= dst.count else { return nil }
            dst[0] = toc
            copyBytes(from: raw, srcStart: pos, count: frameLen, into: &dst, dstStart: 1)
            offset = pos + frameLen
            return total
        case 1:
            guard let frameLen = readOpusFrameLength(raw, pos: &pos) else { return nil }
            let payloadLen = frameLen * 2
            guard pos + payloadLen <= raw.count, 1 + payloadLen <= dst.count else { return nil }
            dst[0] = toc
            copyBytes(from: raw, srcStart: pos, count: payloadLen, into: &dst, dstStart: 1)
            offset = pos + payloadLen
            return 1 + payloadLen
        case 2:
            let len1Start = pos
            guard let len1 = readOpusFrameLength(raw, pos: &pos) else { return nil }
            let len1Bytes = pos - len1Start
            guard let len2 = readOpusFrameLength(raw, pos: &pos) else { return nil }
            let payloadLen = len1 + len2
            let total = 1 + len1Bytes + payloadLen
            guard pos + payloadLen <= raw.count, total <= dst.count else { return nil }
            dst[0] = toc
            copyBytes(from: raw, srcStart: len1Start, count: len1Bytes, into: &dst, dstStart: 1)
            copyBytes(from: raw, srcStart: pos, count: payloadLen, into: &dst, dstStart: 1 + len1Bytes)
            offset = pos + payloadLen
            return total
        default:
            return extractCode3SelfDelimited(raw, start: start, offset: &offset, into: &dst)
        }
    }

    private static func extractCode3SelfDelimited(
        _ raw: UnsafeRawBufferPointer,
        start: Int,
        offset: inout Int,
        into dst: inout [UInt8]
    ) -> Int? {
        var pos = start + 1
        guard pos < raw.count else { return nil }
        let countByte = raw[pos]
        pos += 1
        let isVbr = (countByte & 0x80) != 0
        let hasPadding = (countByte & 0x40) != 0
        let frameCount = Int(countByte & 0x3F)
        guard frameCount >= 1 else { return nil }
        let padBytes = hasPadding ? readOpusPadding(raw, pos: &pos) : 0
        var prefixEnd = pos
        var payloadBytes = padBytes
        if isVbr {
            for _ in 0 ..< (frameCount - 1) {
                guard let len = readOpusFrameLength(raw, pos: &pos) else { return nil }
                payloadBytes += len
            }
            prefixEnd = pos
            guard let lastLen = readOpusFrameLength(raw, pos: &pos) else { return nil }
            payloadBytes += lastLen
        } else {
            guard let frameLen = readOpusFrameLength(raw, pos: &pos) else { return nil }
            payloadBytes += frameLen * frameCount
        }
        let prefixLen = prefixEnd - start
        let total = prefixLen + payloadBytes
        guard pos + payloadBytes <= raw.count, total <= dst.count else { return nil }
        copyBytes(from: raw, srcStart: start, count: prefixLen, into: &dst, dstStart: 0)
        copyBytes(from: raw, srcStart: pos, count: payloadBytes, into: &dst, dstStart: prefixLen)
        offset = pos + payloadBytes
        return total
    }

    private static func readOpusPadding(_ raw: UnsafeRawBufferPointer, pos: inout Int) -> Int {
        var padBytes = 0
        while pos < raw.count {
            let pad = Int(raw[pos])
            pos += 1
            if pad == 255 {
                padBytes += 254
            } else {
                padBytes += pad
                break
            }
        }
        return padBytes
    }

    private static func readOpusFrameLength(_ raw: UnsafeRawBufferPointer, pos: inout Int) -> Int? {
        guard pos < raw.count else { return nil }
        let b0 = Int(raw[pos])
        pos += 1
        if b0 < 252 {
            return b0
        }
        guard pos < raw.count else { return nil }
        let b1 = Int(raw[pos])
        pos += 1
        return 4 * b1 + b0
    }

    private static func copyBytes(
        from raw: UnsafeRawBufferPointer,
        srcStart: Int,
        count: Int,
        into dst: inout [UInt8],
        dstStart: Int
    ) {
        guard count > 0, let srcBase = raw.baseAddress else { return }
        dst.withUnsafeMutableBytes { outRaw in
            guard let dstBase = outRaw.baseAddress else { return }
            dstBase.advanced(by: dstStart).copyMemory(from: srcBase.advanced(by: srcStart), byteCount: count)
        }
    }
}
