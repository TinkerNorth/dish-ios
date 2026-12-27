// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Foundation

/// Clean-room Moonlight RTP video packet parser and multi-block GF(2^8) RS
/// frame reassembler (`UDP 47998`, LGPL-3.0-or-later).
///
/// Reassembles up to 4 multi-FEC blocks per frame using `CDishSimd` GF(2^8)
/// Cauchy/Vandermonde recovery with preallocated reusable slabs (zero
/// steady-state heap allocations) and optional `SS_ENC_VIDEO` AES-128-GCM.
package enum MoonlightVideoPacket {
    package static let rtpHeaderSize = 12
    package static let nvHeaderSize = 16
    package static let frameHeaderSize = 8
    package static let maxFecBlocks = 4
    package static let maxDataShardsPerBlock = 255
    package static let maxParityShardsPerBlock = 64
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
            payloadOffset: offset + nvHeaderSize
        )
    }

    /// Decrypts optional `SS_ENC_VIDEO` AES-128-GCM ciphertext using `rikey`.
    package static func decryptFrame(
        _ ciphertextAndTag: Data,
        frameIndex: UInt32,
        rikey: SymmetricKey
    ) -> Data? {
        guard ciphertextAndTag.count >= 16 else { return nil }
        var iv = Data(count: 12)
        iv[0] = UInt8(truncatingIfNeeded: frameIndex)
        iv[1] = UInt8(truncatingIfNeeded: frameIndex >> 8)
        iv[2] = UInt8(truncatingIfNeeded: frameIndex >> 16)
        iv[3] = UInt8(truncatingIfNeeded: frameIndex >> 24)
        iv[10] = 0x56 // 'V'
        iv[11] = 0x49 // 'I'
        guard let nonce = try? AES.GCM.Nonce(data: iv) else { return nil }
        let ctCount = ciphertextAndTag.count - 16
        let ct = ciphertextAndTag.prefix(ctCount)
        let tag = ciphertextAndTag.suffix(16)
        guard let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag) else { return nil }
        return try? AES.GCM.open(box, using: rikey)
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
/// backed by `CDishSimd` GF(2^8) RS recovery.
package final class MoonlightVideoReassembler {
    private static let initialSlabBytes = 256 * 1024
    private static let initialBlockBytes = 64 * 1024

    private struct BlockState {
        var active = false
        var dataShards = 0
        var shardSize = 0
        var receivedData = 0
        var dataPresent = [UInt64](repeating: 0, count: 4)
        var dataLengths = [Int](repeating: 0, count: MoonlightVideoPacket.maxDataShardsPerBlock)
        var dataSlab = [UInt8](repeating: 0, count: initialBlockBytes)
        var parityCount = 0
        var parityRows = [Int](repeating: 0, count: MoonlightVideoPacket.maxParityShardsPerBlock)
        var paritySlab = [UInt8](repeating: 0, count: 32 * 1024)
        var recoveredCount = 0
        var complete = false

        mutating func reset() {
            active = false
            dataShards = 0
            shardSize = 0
            receivedData = 0
            parityCount = 0
            recoveredCount = 0
            complete = false
            for idx in 0 ..< dataPresent.count {
                dataPresent[idx] = 0
            }
        }

        func hasData(_ index: Int) -> Bool {
            let word = index >> 6
            return word < dataPresent.count && (dataPresent[word] & (UInt64(1) << (index & 63))) != 0
        }

        mutating func markData(_ index: Int) {
            let word = index >> 6
            if word < dataPresent.count {
                dataPresent[word] |= (UInt64(1) << (index & 63))
            }
        }
    }

    private var activeFrame: UInt32 = 0
    private var hasActiveFrame = false
    private var lastCompletedFrame: UInt32 = 0
    private var hasCompletedFrame = false
    private var expectedBlocks = 1
    private var blocks: [BlockState] = (0 ..< MoonlightVideoPacket.maxFecBlocks).map { _ in BlockState() }
    private var scratch = ReedSolomonScratch()
    private var assembledSlab = [UInt8](repeating: 0, count: initialSlabBytes)
    private var rikey: SymmetricKey?

    package init(encryptionKey: Data? = nil) {
        if let encryptionKey, encryptionKey.count == 16 {
            rikey = SymmetricKey(data: encryptionKey)
        }
    }

    package func reset() {
        hasActiveFrame = false
        hasCompletedFrame = false
        activeFrame = 0
        lastCompletedFrame = 0
        resetBlocks()
    }

    /// Ingests one UDP 47998 video datagram. When a full frame is assembled,
    /// invokes `onFrame` with a zero-copy borrow of the Annex-B/OBU bytes.
    package func ingest(
        _ datagram: UnsafeRawBufferPointer,
        onFrame: (MoonlightAssembledFrame, UnsafeBufferPointer<UInt8>) -> Void
    ) {
        guard let header = MoonlightVideoPacket.parseHeader(datagram) else { return }
        if hasCompletedFrame, header.frameIndex <= lastCompletedFrame {
            return
        }
        if !hasActiveFrame || header.frameIndex > activeFrame {
            activeFrame = header.frameIndex
            hasActiveFrame = true
            expectedBlocks = min(header.lastBlock + 1, MoonlightVideoPacket.maxFecBlocks)
            resetBlocks()
        } else if header.frameIndex < activeFrame {
            return
        }
        expectedBlocks = max(expectedBlocks, min(header.lastBlock + 1, MoonlightVideoPacket.maxFecBlocks))
        guard header.currentBlock < MoonlightVideoPacket.maxFecBlocks else { return }
        let payloadLen = datagram.count - header.payloadOffset
        guard payloadLen > 0, let base = datagram.baseAddress else { return }
        let payloadPtr = base.advanced(by: header.payloadOffset).assumingMemoryBound(to: UInt8.self)
        ingestShard(blockIdx: header.currentBlock, header: header, payload: payloadPtr, length: payloadLen)

        guard allBlocksComplete() else { return }
        emitAssembledFrame(onFrame: onFrame)
    }

    private func resetBlocks() {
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
            blocks[blockIdx].shardSize = length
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

    private func ingestDataShard(
        blockIdx: Int,
        index: Int,
        payload: UnsafePointer<UInt8>,
        length: Int,
        shardSize: Int
    ) -> Bool {
        guard index < blocks[blockIdx].dataShards, !blocks[blockIdx].hasData(index) else { return true }
        let needed = blocks[blockIdx].dataShards * shardSize
        if blocks[blockIdx].dataSlab.count < needed {
            blocks[blockIdx].dataSlab.append(contentsOf: repeatElement(0, count: needed - blocks[blockIdx].dataSlab.count))
        }
        blocks[blockIdx].dataSlab.withUnsafeMutableBufferPointer { ptr in
            guard let dst = ptr.baseAddress else { return }
            let out = dst.advanced(by: index * shardSize)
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
        let pSlot = blocks[blockIdx].parityCount
        guard pSlot < MoonlightVideoPacket.maxParityShardsPerBlock else { return }
        let needed = (pSlot + 1) * shardSize
        if blocks[blockIdx].paritySlab.count < needed {
            blocks[blockIdx].paritySlab.append(contentsOf: repeatElement(0, count: needed - blocks[blockIdx].paritySlab.count))
        }
        blocks[blockIdx].paritySlab.withUnsafeMutableBufferPointer { ptr in
            guard let dst = ptr.baseAddress else { return }
            let out = dst.advanced(by: pSlot * shardSize)
            out.update(from: payload, count: length)
            if length < shardSize {
                out.advanced(by: length).update(repeating: 0, count: shardSize - length)
            }
        }
        blocks[blockIdx].parityRows[pSlot] = parityRow
        blocks[blockIdx].parityCount = pSlot + 1
    }

    private func tryRecoverBlock(_ blockIdx: Int) {
        let block = blocks[blockIdx]
        guard !block.complete, block.active else { return }
        let missingCount = block.dataShards - block.receivedData
        guard missingCount > 0, block.parityCount >= missingCount, block.shardSize > 0 else { return }

        populateVideoRsSystem(blockIdx: blockIdx, missingCount: missingCount, shardSize: block.shardSize)
        guard (try? scratch.solveInPlace(order: missingCount, shardSize: block.shardSize)) != nil else { return }
        writeRecoveredVideoBlock(blockIdx: blockIdx, missingCount: missingCount, shardSize: block.shardSize)
    }

    private func populateVideoRsSystem(blockIdx: Int, missingCount: Int, shardSize: Int) {
        scratch.prepare(order: missingCount, shardSize: shardSize)
        scratch.missing.removeAll(keepingCapacity: true)
        let dataShards = blocks[blockIdx].dataShards
        for pos in 0 ..< dataShards where !blocks[blockIdx].hasData(pos) {
            scratch.missing.append(pos)
        }
        for eqIdx in 0 ..< missingCount {
            let row = blocks[blockIdx].parityRows[eqIdx]
            fillVideoRhsRow(blockIdx: blockIdx, eqIdx: eqIdx, row: row, dataShards: dataShards, shardSize: shardSize)
            for col in 0 ..< missingCount {
                scratch.matrix[eqIdx * missingCount + col] = GF256.parityCoefficient(row: row, position: scratch.missing[col])
            }
        }
    }

    private func fillVideoRhsRow(blockIdx: Int, eqIdx: Int, row: Int, dataShards: Int, shardSize: Int) {
        let rhsOff = eqIdx * shardSize
        scratch.rhsSlab.withUnsafeMutableBufferPointer { rhsPtr in
            guard let rhsBase = rhsPtr.baseAddress else { return }
            let dst = rhsBase.advanced(by: rhsOff)
            blocks[blockIdx].paritySlab.withUnsafeBufferPointer { parPtr in
                if let parBase = parPtr.baseAddress {
                    dst.update(from: parBase.advanced(by: eqIdx * shardSize), count: shardSize)
                }
            }
            blocks[blockIdx].dataSlab.withUnsafeBufferPointer { dataPtr in
                guard let dataBase = dataPtr.baseAddress else { return }
                for pos in 0 ..< dataShards where blocks[blockIdx].hasData(pos) {
                    let coeff = GF256.parityCoefficient(row: row, position: pos)
                    GF256.mulAdd(coefficient: coeff, source: dataBase.advanced(by: pos * shardSize), destination: dst, count: shardSize)
                }
            }
        }
    }

    private func writeRecoveredVideoBlock(blockIdx: Int, missingCount: Int, shardSize: Int) {
        for eqIdx in 0 ..< missingCount {
            let pos = scratch.missing[eqIdx]
            scratch.rhsSlab.withUnsafeBufferPointer { srcPtr in
                blocks[blockIdx].dataSlab.withUnsafeMutableBufferPointer { dstPtr in
                    guard let srcBase = srcPtr.baseAddress, let dstBase = dstPtr.baseAddress else { return }
                    dstBase.advanced(by: pos * shardSize).update(from: srcBase.advanced(by: eqIdx * shardSize), count: shardSize)
                }
            }
            blocks[blockIdx].dataLengths[pos] = shardSize
            blocks[blockIdx].markData(pos)
            blocks[blockIdx].receivedData += 1
        }
        blocks[blockIdx].recoveredCount = missingCount
        blocks[blockIdx].complete = true
    }

    private func allBlocksComplete() -> Bool {
        for idx in 0 ..< expectedBlocks where !blocks[idx].complete {
            return false
        }
        return true
    }
}

extension MoonlightVideoReassembler {
    private func emitAssembledFrame(onFrame: (MoonlightAssembledFrame, UnsafeBufferPointer<UInt8>) -> Void) {
        let (totalBytes, totalRecovered) = copyBlocksToAssembledSlab()
        guard totalBytes > MoonlightVideoPacket.frameHeaderSize else {
            hasActiveFrame = false
            return
        }
        let isKeyframe = assembledSlab[4] == 0x02
            || (assembledSlab.count > 12 && assembledSlab[8] == 0x00 && assembledSlab[9] == 0x00)
        let completedFrame = activeFrame
        lastCompletedFrame = completedFrame
        hasCompletedFrame = true
        hasActiveFrame = false
        resetBlocks()
        deliverAssembledFrame(
            completedFrame: completedFrame,
            totalBytes: totalBytes,
            isKeyframe: isKeyframe,
            totalRecovered: totalRecovered,
            onFrame: onFrame
        )
    }

    private func copyBlocksToAssembledSlab() -> (totalBytes: Int, totalRecovered: Int) {
        var totalBytes = 0
        var totalRecovered = 0
        for bIdx in 0 ..< expectedBlocks {
            totalRecovered += blocks[bIdx].recoveredCount
            for sIdx in 0 ..< blocks[bIdx].dataShards {
                totalBytes += blocks[bIdx].dataLengths[sIdx]
            }
        }
        guard totalBytes > MoonlightVideoPacket.frameHeaderSize, totalBytes <= MoonlightVideoPacket.maxFrameBytes else {
            return (0, 0)
        }
        if assembledSlab.count < totalBytes {
            assembledSlab.append(contentsOf: repeatElement(0, count: totalBytes - assembledSlab.count))
        }
        var writeOffset = 0
        assembledSlab.withUnsafeMutableBufferPointer { dstPtr in
            guard let dstBase = dstPtr.baseAddress else { return }
            for bIdx in 0 ..< expectedBlocks {
                let shardSize = blocks[bIdx].shardSize
                blocks[bIdx].dataSlab.withUnsafeBufferPointer { srcPtr in
                    guard let srcBase = srcPtr.baseAddress else { return }
                    for sIdx in 0 ..< blocks[bIdx].dataShards {
                        let len = blocks[bIdx].dataLengths[sIdx]
                        dstBase.advanced(by: writeOffset).update(from: srcBase.advanced(by: sIdx * shardSize), count: len)
                        writeOffset += len
                    }
                }
            }
        }
        return (totalBytes, totalRecovered)
    }

    private func deliverAssembledFrame(
        completedFrame: UInt32,
        totalBytes: Int,
        isKeyframe: Bool,
        totalRecovered: Int,
        onFrame: (MoonlightAssembledFrame, UnsafeBufferPointer<UInt8>) -> Void
    ) {
        let payloadStart = MoonlightVideoPacket.frameHeaderSize
        let payloadLen = totalBytes - payloadStart
        if let rikey {
            let ct = Data(assembledSlab[payloadStart ..< totalBytes])
            guard let plain = MoonlightVideoPacket.decryptFrame(ct, frameIndex: completedFrame, rikey: rikey) else { return }
            plain.withUnsafeBytes { raw in
                let typed = raw.bindMemory(to: UInt8.self)
                let meta = MoonlightAssembledFrame(
                    frameIndex: completedFrame,
                    isKeyframe: isKeyframe,
                    fecRecoveredShards: totalRecovered,
                    byteCount: typed.count
                )
                onFrame(meta, typed)
            }
            return
        }
        assembledSlab.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            let slice = UnsafeBufferPointer(start: base.advanced(by: payloadStart), count: payloadLen)
            let meta = MoonlightAssembledFrame(
                frameIndex: completedFrame,
                isKeyframe: isKeyframe,
                fecRecoveredShards: totalRecovered,
                byteCount: payloadLen
            )
            onFrame(meta, slice)
        }
    }
}
