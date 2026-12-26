// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Preallocated reusable per-frame slab slot owned in-place by `FrameStore`.
///
/// Mutating a `FrameSlab` directly inside `FrameStore.slots[index]` keeps
/// reference counts at 1 so adding thousands of shards per second performs ZERO
/// CoW array copies and ZERO per-shard heap allocations on the steady-state
/// zero-loss path. Parity recovery storage is populated only on packet loss.
struct FrameSlab: Sendable {
    private static let bitsetWords = ShardPlan.maxDataShards / 64
    private static let initialDataCapacity = 256 * 1024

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
    /// Parity shards stored only when loss/parity packets arrive; cleared keeping capacity.
    var parityShards: [Int: [UInt8]] = [:]

    init() {
        dataSlab = [UInt8](repeating: 0, count: Self.initialDataCapacity)
        dataPresentBits = [UInt64](repeating: 0, count: Self.bitsetWords)
        blockCounts = [Int](repeating: 0, count: ShardPlan.maxBlocks)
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
        if !parityShards.isEmpty {
            parityShards.removeAll(keepingCapacity: true)
        }
    }

    mutating func deactivate() {
        active = false
        frame = 0
        storedBytes = 0
        complete = false
        newerSeenAtUs = nil
        if !parityShards.isEmpty {
            parityShards.removeAll(keepingCapacity: true)
        }
    }

    var neededPerBlock: [UInt8] {
        guard let plan else { return [] }
        return (0 ..< plan.blocks).map { UInt8(clamping: max(0, plan.blockDataCount(for: $0) - blockCounts[$0])) }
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
            guard parityShards[shardIndex] == nil else { return 0 }
            parityShards[shardIndex] = Array(payload)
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

    func assembleBytes() throws -> Data {
        guard let plan else { throw ShardRebuildError.insufficientShards }
        if dataShardsReceived == plan.dataShards {
            return dataSlab.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return Data() }
                return Data(bytes: base, count: plan.frameBytes)
            }
        }
        return try assembleWithRecovery(plan: plan)
    }

    private func hasDataShard(_ index: Int) -> Bool {
        (dataPresentBits[index >> 6] & (UInt64(1) << (index & 63))) != 0
    }

    private func assembleWithRecovery(plan: ShardPlan) throws -> Data {
        var rebuiltShards = [[UInt8]](repeating: [], count: plan.dataShards)
        var parityByBlock = [[Int: [UInt8]]](repeating: [:], count: plan.blocks)
        for (shardIndex, shard) in parityShards {
            let loc = plan.parityLocation(for: shardIndex)
            parityByBlock[loc.block][loc.row] = shard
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
                rebuiltShards[globalIndex] = shard
            }
        }
        var out = Data(capacity: plan.frameBytes)
        var remaining = plan.frameBytes
        for shard in rebuiltShards where remaining > 0 {
            let count = min(remaining, shard.count)
            out.append(contentsOf: shard.prefix(count))
            remaining -= count
        }
        return out
    }
}
