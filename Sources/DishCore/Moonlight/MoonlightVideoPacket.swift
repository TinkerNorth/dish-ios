// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Foundation

/// Clean-room Moonlight RTP video packet parser and multi-block GF(2^8)
/// systematic Vandermonde RS frame reassembler (`UDP 47998`, LGPL-3.0-or-later).
///
/// Reassembles up to 4 multi-FEC blocks per frame using `CDishSimd` GF(2^8)
/// Vandermonde recovery with fixed-stride preallocated reusable slabs (zero
/// steady-state heap allocations) and optional `SS_ENC_VIDEO` AES-128-GCM.
package enum MoonlightVideoPacket {
    package static let rtpHeaderSize = 12
    package static let nvHeaderSize = 16
    package static let frameHeaderSize = 8
    package static let maxFecBlocks = 4
    package static let maxDataShardsPerBlock = 255
    package static let maxParityShardsPerBlock = 64
    package static let maxShardBytes = 1500
    package static let maxFrameBytes = 2 * 1024 * 1024

    package static let flagContainsPicData: UInt8 = 0x01
    package static let flagEndOfFrame: UInt8 = 0x02
    package static let flagStartOfFrame: UInt8 = 0x04

    /// Parsed Moonlight RTP + `NV_VIDEO_PACKET` header.
    package struct Header: Equatable, Sendable {
        package let rtpSequence: UInt16
        package let rtpTimestamp: UInt32
        package let streamPacketIndex: UInt32
        package let frameIndex: UInt32
        package let flags: UInt8
        package let currentBlock: Int
        package let lastBlock: Int
        package let shardIndex: Int
        package let dataShards: Int
        package let fecPercentage: Int
        package let nvHeaderOffset: Int
        package let payloadOffset: Int

        package var isStartOfFrame: Bool {
            (flags & MoonlightVideoPacket.flagStartOfFrame) != 0
        }

        package var isEndOfFrame: Bool {
            (flags & MoonlightVideoPacket.flagEndOfFrame) != 0
        }

        package var isParity: Bool {
            dataShards > 0 && shardIndex >= dataShards
        }

        package var parityIndex: Int {
            max(0, shardIndex - dataShards)
        }
    }

    /// Parses RTP(12) + optional 4-byte RTP extension + 16-byte `NV_VIDEO_PACKET`.
    package static func parseHeader(_ datagram: UnsafeRawBufferPointer) -> Header? {
        guard datagram.count >= rtpHeaderSize + nvHeaderSize else { return nil }
        let b0 = datagram[0]
        let csrcCount = Int(b0 & 0x0F)
        let hasExtension = (b0 & 0x10) != 0
        var offset = rtpHeaderSize + csrcCount * 4
        if hasExtension {
            guard datagram.count >= offset + 4 else { return nil }
            let extWords = Int(readU16BE(datagram, at: offset + 2))
            offset += 4 + extWords * 4
        }
        guard datagram.count >= offset + nvHeaderSize else { return nil }
        let rtpSeq = readU16BE(datagram, at: 2)
        let rtpTs = readU32BE(datagram, at: 4)
        let rawStreamIndex = readU32LE(datagram, at: offset)
        let frameIndex = readU32LE(datagram, at: offset + 4)
        let flags = datagram[offset + 8]
        let multiFecBlocks = datagram[offset + 11]
        let fecInfo = readU32LE(datagram, at: offset + 12)

        let currentBlock = Int((multiFecBlocks >> 4) & 0x03)
        let lastBlock = Int((multiFecBlocks >> 6) & 0x03)
        let shardIndex = Int((fecInfo >> 12) & 0x3FF)
        let dataShards = Int((fecInfo >> 22) & 0x3FF)
        let fecPct = Int((fecInfo >> 4) & 0xFF)
        let effectiveDataShards = dataShards > 0 ? dataShards : 1

        return Header(
            rtpSequence: rtpSeq,
            rtpTimestamp: rtpTs,
            streamPacketIndex: rawStreamIndex >> 8,
            frameIndex: frameIndex,
            flags: flags,
            currentBlock: currentBlock,
            lastBlock: max(lastBlock, currentBlock),
            shardIndex: shardIndex,
            dataShards: effectiveDataShards,
            fecPercentage: fecPct,
            nvHeaderOffset: offset,
            payloadOffset: offset + nvHeaderSize
        )
    }

    /// Decrypts optional `SS_ENC_VIDEO` AES-128-GCM ciphertext directly from a
    /// borrowed buffer using a stack-allocated 12-byte nonce (zero ciphertext copy).
    package static func decryptFrame(
        _ ciphertextAndTag: UnsafeRawBufferPointer,
        frameIndex: UInt32,
        rikey: SymmetricKey
    ) -> Data? {
        guard ciphertextAndTag.count >= 16, let base = ciphertextAndTag.baseAddress else { return nil }
        let ivWords = VideoGcmNonce12(frameIndex: frameIndex)
        let nonce: AES.GCM.Nonce? = withUnsafeBytes(of: ivWords) { raw in
            try? AES.GCM.Nonce(data: raw)
        }
        guard let nonce else { return nil }
        let ctCount = ciphertextAndTag.count - 16
        let ct = UnsafeRawBufferPointer(start: base, count: ctCount)
        let tag = UnsafeRawBufferPointer(start: base.advanced(by: ctCount), count: 16)
        guard let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag) else { return nil }
        return try? AES.GCM.open(box, using: rikey)
    }

    /// Convenience `Data` wrapper delegating to the zero-copy buffer decryptor.
    package static func decryptFrame(
        _ ciphertextAndTag: Data,
        frameIndex: UInt32,
        rikey: SymmetricKey
    ) -> Data? {
        ciphertextAndTag.withUnsafeBytes { raw in
            decryptFrame(raw, frameIndex: frameIndex, rikey: rikey)
        }
    }

    private static func readU16BE(_ buf: UnsafeRawBufferPointer, at off: Int) -> UInt16 {
        (UInt16(buf[off]) << 8) | UInt16(buf[off + 1])
    }

    private static func readU32BE(_ buf: UnsafeRawBufferPointer, at off: Int) -> UInt32 {
        (UInt32(buf[off]) << 24) | (UInt32(buf[off + 1]) << 16) | (UInt32(buf[off + 2]) << 8) | UInt32(buf[off + 3])
    }

    private static func readU32LE(_ buf: UnsafeRawBufferPointer, at off: Int) -> UInt32 {
        UInt32(buf[off]) | (UInt32(buf[off + 1]) << 8) | (UInt32(buf[off + 2]) << 16) | (UInt32(buf[off + 3]) << 24)
    }
}

/// Completed video access unit assembled by `MoonlightVideoReassembler`.
package struct MoonlightAssembledFrame: Sendable {
    package let frameIndex: UInt32
    package let isKeyframe: Bool
    package let fecRecoveredShards: Int
    package let byteCount: Int
}

/// Zero-steady-state-allocation multi-block Moonlight video frame reassembler
/// backed by `CDishSimd` GF(2^8) systematic Vandermonde RS recovery.
package final class MoonlightVideoReassembler {
    static let initialSlabBytes = 256 * 1024
    static let shardStride = MoonlightVideoPacket.maxShardBytes
    private static let initialDataSlots = 32
    private static let initialParitySlots = 16

    struct BlockState {
        var active = false
        var dataShards = 0
        var shardSize = 0
        var receivedData = 0
        var dataPresent = [UInt64](repeating: 0, count: 4)
        var recoveredMask = [UInt64](repeating: 0, count: 4)
        var dataLengths = [Int](repeating: 0, count: MoonlightVideoPacket.maxDataShardsPerBlock)
        var dataSlab = [UInt8](repeating: 0, count: initialDataSlots * shardStride)
        var parityCount = 0
        var parityPresent: UInt64 = 0
        var parityRows = [Int](repeating: 0, count: MoonlightVideoPacket.maxParityShardsPerBlock)
        var parityLengths = [Int](repeating: 0, count: MoonlightVideoPacket.maxParityShardsPerBlock)
        var paritySlab = [UInt8](repeating: 0, count: initialParitySlots * shardStride)
        var recoveredCount = 0
        var complete = false

        mutating func reset() {
            active = false
            dataShards = 0
            shardSize = 0
            receivedData = 0
            parityCount = 0
            parityPresent = 0
            recoveredCount = 0
            complete = false
            for idx in 0 ..< dataPresent.count {
                dataPresent[idx] = 0
                recoveredMask[idx] = 0
            }
        }

        func hasData(_ index: Int) -> Bool {
            let word = index >> 6
            return word < dataPresent.count && (dataPresent[word] & (UInt64(1) << (index & 63))) != 0
        }

        func wasRecovered(_ index: Int) -> Bool {
            let word = index >> 6
            return word < recoveredMask.count && (recoveredMask[word] & (UInt64(1) << (index & 63))) != 0
        }

        mutating func markData(_ index: Int) {
            let word = index >> 6
            if word < dataPresent.count {
                dataPresent[word] |= (UInt64(1) << (index & 63))
            }
        }

        mutating func markRecovered(_ index: Int) {
            let word = index >> 6
            if word < recoveredMask.count {
                recoveredMask[word] |= (UInt64(1) << (index & 63))
            }
        }

        func hasParityRow(_ row: Int) -> Bool {
            row >= 0 && row < MoonlightVideoPacket.maxParityShardsPerBlock && (parityPresent & (UInt64(1) << row)) != 0
        }

        mutating func markParityRow(_ row: Int) {
            if row >= 0, row < MoonlightVideoPacket.maxParityShardsPerBlock {
                parityPresent |= (UInt64(1) << row)
            }
        }
    }

    struct FrameState {
        var activeFrame: UInt32 = 0
        var hasActiveFrame = false
        var lastCompletedFrame: UInt32 = 0
        var hasCompletedFrame = false
        var expectedBlocks = 1
    }

    final class FecCache {
        var scratch = ReedSolomonScratch()
        var cachedDataShards = 0
        var cachedParityRows = 0
        var vandermondeParity: [UInt8] = []
        var vandermondeScratch: [UInt8] = []
    }

    var frameState = FrameState()
    var blocks: [BlockState] = (0 ..< MoonlightVideoPacket.maxFecBlocks).map { _ in BlockState() }
    let fecCache = FecCache()
    var assembledSlab = [UInt8](repeating: 0, count: initialSlabBytes)
    let rikey: SymmetricKey?

    package init(encryptionKey: Data? = nil) {
        if let encryptionKey, encryptionKey.count == 16 {
            rikey = SymmetricKey(data: encryptionKey)
        } else {
            rikey = nil
        }
    }

    package func reset() {
        frameState.hasActiveFrame = false
        frameState.hasCompletedFrame = false
        frameState.activeFrame = 0
        frameState.lastCompletedFrame = 0
        resetBlocks()
    }

    /// Ingests one UDP 47998 video datagram. When a full frame is assembled,
    /// invokes `onFrame` with a zero-copy borrow of the Annex-B/OBU bytes.
    package func ingest(
        _ datagram: UnsafeRawBufferPointer,
        onFrame: (MoonlightAssembledFrame, UnsafeBufferPointer<UInt8>) -> Void
    ) {
        guard let header = MoonlightVideoPacket.parseHeader(datagram), let base = datagram.baseAddress else { return }
        if frameState.hasCompletedFrame, header.frameIndex <= frameState.lastCompletedFrame {
            return
        }
        if !frameState.hasActiveFrame || header.frameIndex > frameState.activeFrame {
            frameState.activeFrame = header.frameIndex
            frameState.hasActiveFrame = true
            frameState.expectedBlocks = min(header.lastBlock + 1, MoonlightVideoPacket.maxFecBlocks)
            resetBlocks()
        } else if header.frameIndex < frameState.activeFrame {
            return
        }
        frameState.expectedBlocks = max(frameState.expectedBlocks, min(header.lastBlock + 1, MoonlightVideoPacket.maxFecBlocks))
        guard header.currentBlock < MoonlightVideoPacket.maxFecBlocks else { return }
        let shardOffset = header.isParity ? header.payloadOffset : header.nvHeaderOffset
        let shardLen = datagram.count - shardOffset
        guard shardLen > 0, shardLen <= Self.shardStride else { return }
        if !header.isParity, shardLen <= MoonlightVideoPacket.nvHeaderSize {
            return
        }
        let shardPtr = base.advanced(by: shardOffset).assumingMemoryBound(to: UInt8.self)
        ingestShard(blockIdx: header.currentBlock, header: header, payload: shardPtr, length: shardLen)

        guard allBlocksComplete() else { return }
        emitAssembledFrame(onFrame: onFrame)
    }

    func resetBlocks() {
        for idx in 0 ..< blocks.count {
            blocks[idx].reset()
        }
    }

    private func ingestShard(blockIdx: Int, header: MoonlightVideoPacket.Header, payload: UnsafePointer<UInt8>, length: Int) {
        guard header.dataShards > 0, header.dataShards <= MoonlightVideoPacket.maxDataShardsPerBlock else { return }
        if !blocks[blockIdx].active {
            blocks[blockIdx].active = true
            blocks[blockIdx].dataShards = header.dataShards
            blocks[blockIdx].shardSize = length
        } else if length > blocks[blockIdx].shardSize {
            growShardSize(blockIdx: blockIdx, newSize: length)
        }
        let shardSize = blocks[blockIdx].shardSize
        if !header.isParity {
            let done = ingestDataShard(
                blockIdx: blockIdx,
                index: header.shardIndex,
                payload: payload,
                length: length,
                shardSize: shardSize
            )
            guard !done else { return }
        } else {
            ingestParityShard(blockIdx: blockIdx, parityRow: header.parityIndex, payload: payload, length: length, shardSize: shardSize)
        }
        tryRecoverBlock(blockIdx)
    }

    private func growShardSize(blockIdx: Int, newSize: Int) {
        blocks[blockIdx].shardSize = newSize
        let dataShards = blocks[blockIdx].dataShards
        blocks[blockIdx].dataSlab.withUnsafeMutableBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            for pos in 0 ..< dataShards where blocks[blockIdx].hasData(pos) {
                let existingLen = blocks[blockIdx].dataLengths[pos]
                if existingLen < newSize {
                    base.advanced(by: pos * Self.shardStride + existingLen).update(repeating: 0, count: newSize - existingLen)
                }
            }
        }
        let pCount = blocks[blockIdx].parityCount
        blocks[blockIdx].paritySlab.withUnsafeMutableBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            for slot in 0 ..< pCount {
                let existingLen = blocks[blockIdx].parityLengths[slot]
                if existingLen < newSize {
                    base.advanced(by: slot * Self.shardStride + existingLen).update(repeating: 0, count: newSize - existingLen)
                }
            }
        }
    }

    private func ingestDataShard(
        blockIdx: Int,
        index: Int,
        payload: UnsafePointer<UInt8>,
        length: Int,
        shardSize: Int
    ) -> Bool {
        guard index >= 0, index < blocks[blockIdx].dataShards, !blocks[blockIdx].hasData(index) else { return true }
        let needed = blocks[blockIdx].dataShards * Self.shardStride
        if blocks[blockIdx].dataSlab.count < needed {
            blocks[blockIdx].dataSlab.append(contentsOf: repeatElement(0, count: needed - blocks[blockIdx].dataSlab.count))
        }
        blocks[blockIdx].dataSlab.withUnsafeMutableBufferPointer { ptr in
            guard let dst = ptr.baseAddress else { return }
            let out = dst.advanced(by: index * Self.shardStride)
            out.update(from: payload, count: length)
            if length < shardSize {
                out.advanced(by: length).update(repeating: 0, count: shardSize - length)
            }
        }
        blocks[blockIdx].dataLengths[index] = length
        blocks[blockIdx].markData(index)
        blocks[blockIdx].receivedData += 1
        if blocks[blockIdx].receivedData == blocks[blockIdx].dataShards {
            blocks[blockIdx].complete = true
            return true
        }
        return false
    }

    private func ingestParityShard(
        blockIdx: Int,
        parityRow: Int,
        payload: UnsafePointer<UInt8>,
        length: Int,
        shardSize: Int
    ) {
        guard parityRow >= 0,
              parityRow < MoonlightVideoPacket.maxParityShardsPerBlock,
              !blocks[blockIdx].hasParityRow(parityRow) else { return }
        let pSlot = blocks[blockIdx].parityCount
        guard pSlot < MoonlightVideoPacket.maxParityShardsPerBlock else { return }
        let needed = (pSlot + 1) * Self.shardStride
        if blocks[blockIdx].paritySlab.count < needed {
            blocks[blockIdx].paritySlab.append(contentsOf: repeatElement(0, count: needed - blocks[blockIdx].paritySlab.count))
        }
        blocks[blockIdx].paritySlab.withUnsafeMutableBufferPointer { ptr in
            guard let dst = ptr.baseAddress else { return }
            let out = dst.advanced(by: pSlot * Self.shardStride)
            out.update(from: payload, count: length)
            if length < shardSize {
                out.advanced(by: length).update(repeating: 0, count: shardSize - length)
            }
        }
        blocks[blockIdx].parityRows[pSlot] = parityRow
        blocks[blockIdx].parityLengths[pSlot] = length
        blocks[blockIdx].markParityRow(parityRow)
        blocks[blockIdx].parityCount = pSlot + 1
    }

    private func allBlocksComplete() -> Bool {
        for idx in 0 ..< frameState.expectedBlocks where !blocks[idx].complete {
            return false
        }
        return true
    }
}

private struct VideoGcmNonce12 {
    let w0: UInt32
    let w1: UInt32
    let w2: UInt32

    init(frameIndex: UInt32) {
        w0 = frameIndex.littleEndian
        w1 = 0
        // Bytes 10..11 in LE layout: 0x56 ('V') at byte 10, 0x49 ('I') at byte 11
        w2 = UInt32(0x4956_0000).littleEndian
    }
}
