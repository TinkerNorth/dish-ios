// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Preallocated reusable per-frame slab slot owned in-place by `FrameStore`.
///
/// Mutating a `FrameSlab` directly inside `FrameStore.slots[index]` keeps
/// reference counts at 1 so ingesting both data and parity shards and borrowing
/// assembled frame bytes into VideoToolbox performs ZERO CoW copies and ZERO
/// steady-state heap allocations.
struct FrameSlab: Sendable {
    private static let bitsetWords = ShardPlan.maxDataShards / 64
    private static let initialDataCapacity = 256 * 1024
    private static let initialParityCapacity = 32 * 1024
    private static let initialParitySlotCapacity = 32
    static let maxRetainedDataSlab = 512 * 1024
    static let maxRetainedParitySlab = 64 * 1024

    var active = false
    var frame: UInt32 = 0
    var refFrame: UInt32 = 0
    var isKeyframe = false
    var isHdr10 = false
    var isChroma444 = false
    var capture10us: UInt16 = 0
    var encode10us: UInt16 = 0
    var plan = ShardPlan(frameBytes: 1, dataShards: 1)
    var sendTimeUs: UInt32 = 0
    var captureAgeUs: UInt32 = 0
    var firstArrivalUs: UInt64 = 0
    var packetsReceived = 0
    var dataShardsReceived = 0
    var storedBytes = 0
    var complete = false
    var completedAtUs: UInt64 = 0
    var newerSeenAtUs: UInt64?

    /// Contiguous preallocated data slab written in-place at `shard * shardSize`.
    var dataSlab: [UInt8]
    /// Fixed 4,096-bit presence bitset (`64 × UInt64`) for received data shards.
    var dataPresentBits: [UInt64]
    /// Fixed 32-element block shard counters (`maxBlocks == 32`).
    var blockCounts: [Int]
    /// Preallocated flat parity slab & metadata tables (zero per-parity-shard heap allocs).
    var paritySlab: [UInt8]
    var parityKeys: [Int]
    var parityOffsets: [Int]
    var parityLengths: [Int]
    var parityCount = 0
    var parityBytesUsed = 0
    /// Reusable zero-steady-state-allocation Cauchy RS workspace.
    var rsScratch = ReedSolomonScratch()

    init() {
        dataSlab = [UInt8](repeating: 0, count: Self.initialDataCapacity)
        dataPresentBits = [UInt64](repeating: 0, count: Self.bitsetWords)
        blockCounts = [Int](repeating: 0, count: ShardPlan.maxBlocks)
        paritySlab = [UInt8](repeating: 0, count: Self.initialParityCapacity)
        parityKeys = [Int](repeating: 0, count: Self.initialParitySlotCapacity)
        parityOffsets = [Int](repeating: 0, count: Self.initialParitySlotCapacity)
        parityLengths = [Int](repeating: 0, count: Self.initialParitySlotCapacity)
    }

    mutating func configure(header: ScreenWire.VideoHeader, plan: ShardPlan, arrivalUs: UInt64) {
        active = true
        frame = header.frame
        refFrame = header.refFrame
        isKeyframe = header.isKeyframe
        isHdr10 = header.isHdr10
        isChroma444 = header.isChroma444
        capture10us = header.capture10us
        encode10us = header.encode10us
        self.plan = plan
        sendTimeUs = header.sendTimeUs
        captureAgeUs = header.captureAgeUs
        firstArrivalUs = arrivalUs
        packetsReceived = 0
        dataShardsReceived = 0
        storedBytes = 0
        complete = false
        completedAtUs = 0
        newerSeenAtUs = nil
        parityCount = 0
        parityBytesUsed = 0
        if dataSlab.count < plan.frameBytes {
            let nextSize = max(plan.frameBytes, dataSlab.count * 2)
            dataSlab = [UInt8](repeating: 0, count: nextSize)
        }
        let wordsNeeded = (plan.dataShards + 63) >> 6
        var word = 0
        while word < wordsNeeded {
            dataPresentBits[word] = 0
            word += 1
        }
        var block = 0
        while block < plan.blocks {
            blockCounts[block] = 0
            block += 1
        }
    }

    mutating func deactivate() {
        active = false
        frame = 0
        isHdr10 = false
        isChroma444 = false
        capture10us = 0
        encode10us = 0
        storedBytes = 0
        complete = false
        newerSeenAtUs = nil
        parityCount = 0
        parityBytesUsed = 0
    }

    /// Trims slabs grown past the steady-state ceiling strictly on cold reset/teardown
    /// (`ERR-WIRE-16`, `APP-EDGE-24`) — NEVER invoked mid-stream on `mediaReceive`.
    mutating func trimOversizedSlabs() {
        if dataSlab.count > Self.maxRetainedDataSlab {
            dataSlab = [UInt8](repeating: 0, count: Self.maxRetainedDataSlab)
        }
        if paritySlab.count > Self.maxRetainedParitySlab {
            paritySlab = [UInt8](repeating: 0, count: Self.maxRetainedParitySlab)
        }
        if parityKeys.count > Self.initialParitySlotCapacity {
            parityKeys = [Int](repeating: 0, count: Self.initialParitySlotCapacity)
            parityOffsets = [Int](repeating: 0, count: Self.initialParitySlotCapacity)
            parityLengths = [Int](repeating: 0, count: Self.initialParitySlotCapacity)
        }
    }

    func writeNeededPerBlock(into buffer: inout [UInt8]) {
        buffer.removeAll(keepingCapacity: true)
        guard let plan else { return }
        var block = 0
        while block < plan.blocks {
            let missing = max(0, plan.blockDataCount(for: block) - blockCounts[block])
            buffer.append(UInt8(clamping: missing))
            block += 1
        }
    }

    var neededPerBlock: [UInt8] {
        var out: [UInt8] = []
        if let plan {
            out.reserveCapacity(plan.blocks)
        }
        writeNeededPerBlock(into: &out)
        return out
    }

    private var allBlocksComplete: Bool {
        guard let plan else { return false }
        var block = 0
        while block < plan.blocks {
            if blockCounts[block] < plan.blockDataCount(for: block) {
                return false
            }
            block += 1
        }
        return true
    }

    func matches(header: ScreenWire.VideoHeader, payloadCount: Int) -> Bool {
        guard let plan else { return false }
        return header.frameBytes == UInt32(plan.frameBytes)
            && header.dataShards == UInt16(plan.dataShards)
            && header.isKeyframe == isKeyframe
            && header.isHdr10 == isHdr10
            && header.isChroma444 == isChroma444
            && header.refFrame == refFrame
            && plan.expectedShardLength(for: Int(header.shard)) == payloadCount
    }

    mutating func addShard(
        index shardIndex: Int,
        payload: UnsafeRawBufferPointer,
        arrivalUs: UInt64,
        capture10us: UInt16 = 0,
        encode10us: UInt16 = 0
    ) -> Int {
        guard let plan else { return 0 }
        if self.capture10us == 0, capture10us > 0 {
            self.capture10us = capture10us
        }
        if self.encode10us == 0, encode10us > 0 {
            self.encode10us = encode10us
        }
        if shardIndex < plan.dataShards {
            let wordIdx = shardIndex >> 6
            let mask = UInt64(1) << (shardIndex & 63)
            guard (dataPresentBits[wordIdx] & mask) == 0 else { return 0 }
            let offset = shardIndex * plan.shardSize
            let count = payload.count
            if let src = payload.baseAddress, count > 0 {
                dataSlab.withUnsafeMutableBytes { dst in
                    guard let dstBase = dst.baseAddress else { return }
                    dstBase.advanced(by: offset).copyMemory(from: src, byteCount: count)
                }
            }
            dataPresentBits[wordIdx] |= mask
            dataShardsReceived += 1
            blockCounts[plan.dataLocation(for: shardIndex).block] += 1
        } else {
            guard storeParityShard(index: shardIndex, payload: payload) else { return 0 }
            blockCounts[plan.parityLocation(for: shardIndex).block] += 1
        }
        let added = payload.count
        storedBytes += added
        packetsReceived += 1
        if !complete, allBlocksComplete {
            complete = true
            completedAtUs = arrivalUs
        }
        return added
    }

    /// Ensures the full assembled frame bytes reside contiguously in `dataSlab`
    /// (`0 ..< plan.frameBytes`). Zero-loss frames are already assembled in place
    /// with ZERO copies and ZERO allocations; lost data shards are recovered
    /// via Cauchy RS directly into `dataSlab`.
    mutating func ensureAssembledInSlab() throws {
        guard let plan else { throw ShardRebuildError.insufficientShards }
        if dataShardsReceived == plan.dataShards {
            return
        }
        try recoverIntoDataSlab(plan: plan)
    }

    private mutating func storeParityShard(index shardIndex: Int, payload: UnsafeRawBufferPointer) -> Bool {
        var scan = 0
        while scan < parityCount {
            if parityKeys[scan] == shardIndex {
                return false
            }
            scan += 1
        }
        let count = payload.count
        let offset = parityBytesUsed
        let requiredBytes = offset + count
        if paritySlab.count < requiredBytes {
            growParitySlab(minSize: requiredBytes)
        }
        if parityCount >= parityKeys.count {
            let nextSlots = max(parityCount + 1, parityKeys.count * 2)
            parityKeys.append(contentsOf: repeatElement(0, count: nextSlots - parityKeys.count))
            parityOffsets.append(contentsOf: repeatElement(0, count: nextSlots - parityOffsets.count))
            parityLengths.append(contentsOf: repeatElement(0, count: nextSlots - parityLengths.count))
        }
        if let src = payload.baseAddress, count > 0 {
            paritySlab.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress else { return }
                dstBase.advanced(by: offset).copyMemory(from: src, byteCount: count)
            }
        }
        parityKeys[parityCount] = shardIndex
        parityOffsets[parityCount] = offset
        parityLengths[parityCount] = count
        parityCount += 1
        parityBytesUsed = requiredBytes
        return true
    }

    private mutating func growParitySlab(minSize: Int) {
        let nextSize = max(minSize, paritySlab.count * 2)
        var grown = [UInt8](repeating: 0, count: nextSize)
        if parityBytesUsed > 0 {
            paritySlab.withUnsafeBytes { src in
                grown.withUnsafeMutableBytes { dst in
                    if let srcBase = src.baseAddress, let dstBase = dst.baseAddress {
                        dstBase.copyMemory(from: srcBase, byteCount: parityBytesUsed)
                    }
                }
            }
        }
        paritySlab = grown
    }
}

extension FrameSlab {
    private func hasDataShard(_ index: Int) -> Bool {
        (dataPresentBits[index >> 6] & (UInt64(1) << (index & 63))) != 0
    }

    mutating func recoverIntoDataSlab(plan: ShardPlan) throws {
        let shardSize = plan.shardSize
        for blockIndex in 0 ..< plan.blocks {
            let blockSize = plan.blockDataCount(for: blockIndex)
            rsScratch.missing.removeAll(keepingCapacity: true)
            var position = 0
            while position < blockSize {
                let globalIndex = plan.dataShardIndex(block: blockIndex, position: position)
                if !hasDataShard(globalIndex) {
                    rsScratch.missing.append(position)
                }
                position += 1
            }
            let missingCount = rsScratch.missing.count
            guard missingCount > 0 else { continue }
            collectParityRows(for: blockIndex, needed: missingCount, plan: plan)
            guard rsScratch.parityRows.count == missingCount else {
                throw ShardRebuildError.insufficientShards
            }
            rsScratch.prepare(order: missingCount, shardSize: shardSize)
            populateRhsAndMatrix(
                blockIndex: blockIndex,
                blockSize: blockSize,
                missingCount: missingCount,
                plan: plan
            )
            try rsScratch.solveInPlace(order: missingCount, shardSize: shardSize)
            writeRecoveredMissingShards(blockIndex: blockIndex, missingCount: missingCount, plan: plan)
        }
    }

    private mutating func collectParityRows(for blockIndex: Int, needed: Int, plan: ShardPlan) {
        rsScratch.parityRows.removeAll(keepingCapacity: true)
        rsScratch.paritySlotIdx.removeAll(keepingCapacity: true)
        var pIdx = 0
        while pIdx < parityCount, rsScratch.parityRows.count < needed {
            let loc = plan.parityLocation(for: parityKeys[pIdx])
            if loc.block == blockIndex {
                rsScratch.parityRows.append(loc.row)
                rsScratch.paritySlotIdx.append(pIdx)
            }
            pIdx += 1
        }
    }

    private mutating func populateRhsAndMatrix(
        blockIndex: Int,
        blockSize: Int,
        missingCount: Int,
        plan: ShardPlan
    ) {
        let shardSize = plan.shardSize
        for eqIdx in 0 ..< missingCount {
            let row = rsScratch.parityRows[eqIdx]
            let pSlot = rsScratch.paritySlotIdx[eqIdx]
            let pOff = parityOffsets[pSlot]
            let pLen = min(parityLengths[pSlot], shardSize)
            let rhsOff = eqIdx * shardSize
            rsScratch.rhsSlab.withUnsafeMutableBufferPointer { rhsPtr in
                guard let rhsBase = rhsPtr.baseAddress else { return }
                let dst = rhsBase.advanced(by: rhsOff)
                paritySlab.withUnsafeBufferPointer { parPtr in
                    if let parBase = parPtr.baseAddress, pLen > 0 {
                        dst.update(from: parBase.advanced(by: pOff), count: pLen)
                    }
                }
                if pLen < shardSize {
                    dst.advanced(by: pLen).update(repeating: 0, count: shardSize - pLen)
                }
                dataSlab.withUnsafeBufferPointer { dataPtr in
                    guard let dataBase = dataPtr.baseAddress else { return }
                    for pos in 0 ..< blockSize {
                        let globalIdx = plan.dataShardIndex(block: blockIndex, position: pos)
                        let wordIdx = globalIdx >> 6
                        guard wordIdx < dataPresentBits.count,
                              (dataPresentBits[wordIdx] & (UInt64(1) << (globalIdx & 63))) != 0,
                              let expectedLen = plan.expectedShardLength(for: globalIdx) else { continue }
                        let coeff = GF256.parityCoefficient(row: row, position: pos)
                        let src = dataBase.advanced(by: globalIdx * shardSize)
                        GF256.mulAdd(coefficient: coeff, source: src, destination: dst, count: min(expectedLen, shardSize))
                    }
                }
            }
            for col in 0 ..< missingCount {
                rsScratch.matrix[eqIdx * missingCount + col] = GF256.parityCoefficient(
                    row: row,
                    position: rsScratch.missing[col]
                )
            }
        }
    }

    private mutating func writeRecoveredMissingShards(blockIndex: Int, missingCount: Int, plan: ShardPlan) {
        let shardSize = plan.shardSize
        for eqIdx in 0 ..< missingCount {
            let pos = rsScratch.missing[eqIdx]
            let globalIndex = plan.dataShardIndex(block: blockIndex, position: pos)
            guard let expectedLen = plan.expectedShardLength(for: globalIndex) else { continue }
            let dstOffset = globalIndex * shardSize
            let srcOffset = eqIdx * shardSize
            let copyCount = min(expectedLen, shardSize)
            guard copyCount > 0 else { continue }
            rsScratch.rhsSlab.withUnsafeBufferPointer { srcPtr in
                dataSlab.withUnsafeMutableBufferPointer { dstPtr in
                    guard let srcBase = srcPtr.baseAddress, let dstBase = dstPtr.baseAddress else { return }
                    dstBase.advanced(by: dstOffset).update(from: srcBase.advanced(by: srcOffset), count: copyCount)
                }
            }
        }
    }
}
