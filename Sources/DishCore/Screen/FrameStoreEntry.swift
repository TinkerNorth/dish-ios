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

    var active = false
    var frame: UInt32 = 0
    var refFrame: UInt32 = 0
    var isKeyframe = false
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

    init() {
        dataSlab = [UInt8](repeating: 0, count: Self.initialDataCapacity)
        dataPresentBits = [UInt64](repeating: 0, count: Self.bitsetWords)
        blockCounts = [Int](repeating: 0, count: ShardPlan.maxBlocks)
        paritySlab = [UInt8](repeating: 0, count: Self.initialParityCapacity)
        parityKeys = [Int](repeating: 0, count: Self.initialParitySlotCapacity)
        parityOffsets = [Int](repeating: 0, count: Self.initialParitySlotCapacity)
        parityLengths = [Int](repeating: 0, count: Self.initialParitySlotCapacity)
    }

    mutating func configure(
        frame: UInt32,
        refFrame: UInt32,
        isKeyframe: Bool,
        plan: ShardPlan,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        arrivalUs: UInt64
    ) {
        active = true
        self.frame = frame
        self.refFrame = refFrame
        self.isKeyframe = isKeyframe
        self.plan = plan
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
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
        storedBytes = 0
        complete = false
        newerSeenAtUs = nil
        parityCount = 0
        parityBytesUsed = 0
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

    func matches(frameBytes: UInt32, dataShards: UInt16, isKeyframe: Bool, refFrame: UInt32, shard: UInt16, payloadCount: Int) -> Bool {
        guard let plan else { return false }
        return frameBytes == UInt32(plan.frameBytes)
            && dataShards == UInt16(plan.dataShards)
            && isKeyframe == self.isKeyframe
            && refFrame == self.refFrame
            && plan.expectedShardLength(for: Int(shard)) == payloadCount
    }

    mutating func addShard(index shardIndex: Int, payload: UnsafeRawBufferPointer, arrivalUs: UInt64) -> Int {
        guard let plan else { return 0 }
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

    /// Direct non-generic zero-copy borrow of assembled frame bytes from `dataSlab`.
    func withReadySlabBytes(_ body: (UnsafeRawBufferPointer) -> Void) {
        let count = plan?.frameBytes ?? 0
        dataSlab.withUnsafeBytes { raw in
            body(UnsafeRawBufferPointer(start: raw.baseAddress, count: count))
        }
    }

    mutating func assembleBytes() throws -> Data {
        try ensureAssembledInSlab()
        let count = plan?.frameBytes ?? 0
        return dataSlab.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, count > 0 else { return Data() }
            return Data(bytes: base, count: count)
        }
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
            let nextSize = max(requiredBytes, paritySlab.count * 2)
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

    private func hasDataShard(_ index: Int) -> Bool {
        (dataPresentBits[index >> 6] & (UInt64(1) << (index & 63))) != 0
    }

    private mutating func recoverIntoDataSlab(plan: ShardPlan) throws {
        var parityByBlock = [[Int: [UInt8]]](repeating: [:], count: plan.blocks)
        var pIdx = 0
        while pIdx < parityCount {
            let shardIndex = parityKeys[pIdx]
            let start = parityOffsets[pIdx]
            let length = parityLengths[pIdx]
            let loc = plan.parityLocation(for: shardIndex)
            parityByBlock[loc.block][loc.row] = Array(paritySlab[start ..< (start + length)])
            pIdx += 1
        }
        for blockIndex in 0 ..< plan.blocks {
            let blockSize = plan.blockDataCount(for: blockIndex)
            var dataHave: [Int: [UInt8]] = [:]
            dataHave.reserveCapacity(blockSize)
            for position in 0 ..< blockSize {
                let globalIndex = plan.dataShardIndex(block: blockIndex, position: position)
                if hasDataShard(globalIndex), let expectedLen = plan.expectedShardLength(for: globalIndex) {
                    let start = globalIndex * plan.shardSize
                    dataHave[position] = Array(dataSlab[start ..< (start + expectedLen)])
                }
            }
            let recovered = try ShardRebuild.rebuildBlock(
                blockSize: blockSize,
                shardSize: plan.shardSize,
                dataHave: dataHave,
                parityHave: parityByBlock[blockIndex]
            )
            for (position, shard) in recovered.enumerated() {
                let globalIndex = plan.dataShardIndex(block: blockIndex, position: position)
                guard let expectedLen = plan.expectedShardLength(for: globalIndex) else { continue }
                let dstOffset = globalIndex * plan.shardSize
                let copyCount = min(expectedLen, shard.count)
                if copyCount > 0 {
                    shard.withUnsafeBytes { src in
                        dataSlab.withUnsafeMutableBytes { dst in
                            if let srcBase = src.baseAddress, let dstBase = dst.baseAddress {
                                dstBase.advanced(by: dstOffset).copyMemory(from: srcBase, byteCount: copyCount)
                            }
                        }
                    }
                }
            }
        }
    }
}
