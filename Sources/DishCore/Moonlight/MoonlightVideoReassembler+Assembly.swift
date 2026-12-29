// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

extension MoonlightVideoReassembler {
    func tryRecoverBlock(_ blockIdx: Int) {
        let block = blocks[blockIdx]
        guard !block.complete, block.active else { return }
        let missingCount = block.dataShards - block.receivedData
        guard missingCount > 0, block.parityCount >= missingCount, block.shardSize > 0 else { return }

        var maxRow = 0
        for idx in 0 ..< missingCount {
            maxRow = max(maxRow, block.parityRows[idx])
        }
        ensureVandermondeMatrix(dataShards: block.dataShards, requiredParityRows: maxRow + 1)
        populateVideoRsSystem(blockIdx: blockIdx, missingCount: missingCount, shardSize: block.shardSize)
        guard (try? fecCache.scratch.solveInPlace(order: missingCount, shardSize: block.shardSize)) != nil else { return }
        writeRecoveredVideoBlock(blockIdx: blockIdx, missingCount: missingCount, shardSize: block.shardSize)
    }

    private func ensureVandermondeMatrix(dataShards: Int, requiredParityRows: Int) {
        guard dataShards != fecCache.cachedDataShards || requiredParityRows > fecCache.cachedParityRows else { return }
        let rows = min(max(requiredParityRows, 1), 256 - dataShards)
        GF256.fillVandermondeParityMatrix(
            dataShards: dataShards,
            parityShards: rows,
            into: &fecCache.vandermondeParity,
            scratch: &fecCache.vandermondeScratch
        )
        fecCache.cachedDataShards = dataShards
        fecCache.cachedParityRows = rows
    }

    private func populateVideoRsSystem(blockIdx: Int, missingCount: Int, shardSize: Int) {
        fecCache.scratch.prepare(order: missingCount, shardSize: shardSize)
        fecCache.scratch.missing.removeAll(keepingCapacity: true)
        let dataShards = blocks[blockIdx].dataShards
        for pos in 0 ..< dataShards where !blocks[blockIdx].hasData(pos) {
            fecCache.scratch.missing.append(pos)
        }
        for eqIdx in 0 ..< missingCount {
            let row = blocks[blockIdx].parityRows[eqIdx]
            fillVideoRhsRow(blockIdx: blockIdx, eqIdx: eqIdx, row: row, dataShards: dataShards, shardSize: shardSize)
            for col in 0 ..< missingCount {
                let missingPos = fecCache.scratch.missing[col]
                let coeff = fecCache.vandermondeParity[row * dataShards + missingPos]
                fecCache.scratch.matrix[eqIdx * missingCount + col] = coeff
            }
        }
    }

    private func fillVideoRhsRow(blockIdx: Int, eqIdx: Int, row: Int, dataShards: Int, shardSize: Int) {
        let rhsOff = eqIdx * shardSize
        fecCache.scratch.rhsSlab.withUnsafeMutableBufferPointer { rhsPtr in
            guard let rhsBase = rhsPtr.baseAddress else { return }
            let dst = rhsBase.advanced(by: rhsOff)
            blocks[blockIdx].paritySlab.withUnsafeBufferPointer { parPtr in
                if let parBase = parPtr.baseAddress {
                    dst.update(from: parBase.advanced(by: eqIdx * Self.shardStride), count: shardSize)
                }
            }
            blocks[blockIdx].dataSlab.withUnsafeBufferPointer { dataPtr in
                guard let dataBase = dataPtr.baseAddress else { return }
                for pos in 0 ..< dataShards where blocks[blockIdx].hasData(pos) {
                    let coeff = fecCache.vandermondeParity[row * dataShards + pos]
                    GF256.mulAdd(
                        coefficient: coeff,
                        source: dataBase.advanced(by: pos * Self.shardStride),
                        destination: dst,
                        count: shardSize
                    )
                }
            }
        }
    }

    private func writeRecoveredVideoBlock(blockIdx: Int, missingCount: Int, shardSize: Int) {
        for eqIdx in 0 ..< missingCount {
            let pos = fecCache.scratch.missing[eqIdx]
            fecCache.scratch.rhsSlab.withUnsafeBufferPointer { srcPtr in
                blocks[blockIdx].dataSlab.withUnsafeMutableBufferPointer { dstPtr in
                    guard let srcBase = srcPtr.baseAddress, let dstBase = dstPtr.baseAddress else { return }
                    dstBase.advanced(by: pos * Self.shardStride).update(from: srcBase.advanced(by: eqIdx * shardSize), count: shardSize)
                }
            }
            blocks[blockIdx].dataLengths[pos] = shardSize
            blocks[blockIdx].markData(pos)
            blocks[blockIdx].markRecovered(pos)
            blocks[blockIdx].receivedData += 1
        }
        blocks[blockIdx].recoveredCount = missingCount
        blocks[blockIdx].complete = true
    }

    func emitAssembledFrame(onFrame: (MoonlightAssembledFrame, UnsafeBufferPointer<UInt8>) -> Void) {
        let (totalBytes, totalRecovered) = copyBlocksToAssembledSlab()
        guard totalBytes > MoonlightVideoPacket.frameHeaderSize else {
            frameState.hasActiveFrame = false
            return
        }
        let isKeyframe = detectKeyframe(totalBytes: totalBytes)
        let completedFrame = frameState.activeFrame
        frameState.lastCompletedFrame = completedFrame
        frameState.hasCompletedFrame = true
        frameState.hasActiveFrame = false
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
        let nvSize = MoonlightVideoPacket.nvHeaderSize
        let lastPayloadHint = readLastPayloadLengthHint()
        var totalBytes = 0
        var totalRecovered = 0
        for bIdx in 0 ..< frameState.expectedBlocks {
            totalRecovered += blocks[bIdx].recoveredCount
            let shards = blocks[bIdx].dataShards
            for sIdx in 0 ..< shards {
                totalBytes += shardPayloadLength(blockIdx: bIdx, shardIdx: sIdx, nvSize: nvSize, lastHint: lastPayloadHint)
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
            for bIdx in 0 ..< frameState.expectedBlocks {
                let shards = blocks[bIdx].dataShards
                blocks[bIdx].dataSlab.withUnsafeBufferPointer { srcPtr in
                    guard let srcBase = srcPtr.baseAddress else { return }
                    for sIdx in 0 ..< shards {
                        let len = shardPayloadLength(blockIdx: bIdx, shardIdx: sIdx, nvSize: nvSize, lastHint: lastPayloadHint)
                        guard len > 0 else { continue }
                        let srcOffset = sIdx * Self.shardStride + nvSize
                        dstBase.advanced(by: writeOffset).update(from: srcBase.advanced(by: srcOffset), count: len)
                        writeOffset += len
                    }
                }
            }
        }
        return (writeOffset, totalRecovered)
    }

    private func readLastPayloadLengthHint() -> Int {
        guard frameState.expectedBlocks > 0,
              blocks[0].dataShards > 0,
              blocks[0].dataLengths[0] >= MoonlightVideoPacket.nvHeaderSize + MoonlightVideoPacket.frameHeaderSize else
        {
            return 0
        }
        let off = MoonlightVideoPacket.nvHeaderSize + 6
        return Int(UInt16(blocks[0].dataSlab[off]) | (UInt16(blocks[0].dataSlab[off + 1]) << 8))
    }

    private func shardPayloadLength(blockIdx: Int, shardIdx: Int, nvSize: Int, lastHint: Int) -> Int {
        let rawLen = max(0, blocks[blockIdx].dataLengths[shardIdx] - nvSize)
        let isFinalShard = (blockIdx == frameState.expectedBlocks - 1) && (shardIdx == blocks[blockIdx].dataShards - 1)
        if isFinalShard, blocks[blockIdx].wasRecovered(shardIdx), lastHint > 0, lastHint <= rawLen {
            return lastHint
        }
        return rawLen
    }

    /// Determines keyframe status from Sunshine's `FRAME_HEADER` byte 4 (`2 = IDR`,
    /// `1 = P-frame`) and, when unspecified (`0`) on unencrypted streams, inspects the
    /// actual Annex-B NAL unit type (never matching generic `00 00` start codes).
    private func detectKeyframe(totalBytes: Int) -> Bool {
        let frameType = assembledSlab[4]
        if frameType == 0x02 {
            return true
        }
        if frameType == 0x01 {
            return false
        }
        guard rikey == nil else { return false }
        let start = MoonlightVideoPacket.frameHeaderSize
        return annexBStartsWithKeyframeNal(start: start, end: totalBytes)
    }

    private func annexBStartsWithKeyframeNal(start: Int, end: Int) -> Bool {
        var idx = start
        let limit = min(end, start + 64)
        while idx + 4 < limit {
            var nalStart = -1
            if assembledSlab[idx] == 0x00, assembledSlab[idx + 1] == 0x00 {
                if assembledSlab[idx + 2] == 0x01 {
                    nalStart = idx + 3
                } else if assembledSlab[idx + 2] == 0x00, assembledSlab[idx + 3] == 0x01 {
                    nalStart = idx + 4
                }
            }
            if nalStart >= 0, nalStart < end {
                let firstByte = assembledSlab[nalStart]
                let avcType = firstByte & 0x1F
                if avcType == 5 || avcType == 7 {
                    return true
                }
                let hevcType = (firstByte >> 1) & 0x3F
                if (19 ... 21).contains(hevcType) || (32 ... 34).contains(hevcType) {
                    return true
                }
                return false
            }
            idx += 1
        }
        return false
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
            let plain: Data? = assembledSlab.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return nil }
                let ctSlice = UnsafeRawBufferPointer(start: base.advanced(by: payloadStart), count: payloadLen)
                return MoonlightVideoPacket.decryptFrame(ctSlice, frameIndex: completedFrame, rikey: rikey)
            }
            guard let plain else { return }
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
