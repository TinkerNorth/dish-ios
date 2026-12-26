// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Per-frame shard reassembly slot owned by `FrameStore`.
/// Stores shard `Data` slices directly without extra `[UInt8]` copies and
/// assembles 0-loss frames in a single pass, falling back to GF(2^8) Cauchy RS
/// recovery only when at least one data shard is missing.
struct FrameEntry: Sendable {
    let frame: UInt32
    let refFrame: UInt32
    let isKeyframe: Bool
    let isHdr10: Bool
    let plan: ShardPlan
    let sendTimeUs: UInt32
    let captureAgeUs: UInt32
    var capture10us: UInt16
    var encode10us: UInt16
    let firstArrivalUs: UInt64
    var packetsReceived = 0
    var dataShards: [Data?]
    var dataShardsReceived = 0
    var parityShards: [Int: Data] = [:]
    var blockCounts: [Int]
    var storedBytes = 0
    var complete = false
    var completedAtUs: UInt64 = 0
    var newerSeenAtUs: UInt64?

    init(packet: MediaVideoPacket, plan: ShardPlan, arrivalUs: UInt64) {
        frame = packet.frame
        refFrame = packet.refFrame
        isKeyframe = packet.isKeyframe
        isHdr10 = packet.isHdr10
        self.plan = plan
        sendTimeUs = packet.sendTimeUs
        captureAgeUs = packet.captureAgeUs
        capture10us = packet.capture10us
        encode10us = packet.encode10us
        firstArrivalUs = arrivalUs
        dataShards = [Data?](repeating: nil, count: plan.dataShards)
        blockCounts = [Int](repeating: 0, count: plan.blocks)
    }

    var neededPerBlock: [UInt8] {
        (0 ..< plan.blocks).map { UInt8(clamping: max(0, plan.blockData[$0] - blockCounts[$0])) }
    }

    private var allBlocksComplete: Bool {
        for block in 0 ..< plan.blocks where blockCounts[block] < plan.blockData[block] {
            return false
        }
        return true
    }

    func matches(_ packet: MediaVideoPacket) -> Bool {
        packet.frameBytes == UInt32(plan.frameBytes)
            && packet.dataShards == UInt16(plan.dataShards)
            && packet.isKeyframe == isKeyframe
            && packet.isHdr10 == isHdr10
            && packet.refFrame == refFrame
            && plan.expectedShardLength(for: Int(packet.shard)) == packet.payload.count
    }

    mutating func addShard(_ packet: MediaVideoPacket, arrivalUs: UInt64) -> Int {
        if capture10us == 0, packet.capture10us != 0 {
            capture10us = packet.capture10us
        }
        if encode10us == 0, packet.encode10us != 0 {
            encode10us = packet.encode10us
        }
        let shardIndex = Int(packet.shard)
        if shardIndex < plan.dataShards {
            guard dataShards[shardIndex] == nil else { return 0 }
            dataShards[shardIndex] = packet.payload
            dataShardsReceived += 1
            blockCounts[plan.dataLocation(for: shardIndex).block] += 1
        } else {
            guard parityShards[shardIndex] == nil else { return 0 }
            parityShards[shardIndex] = packet.payload
            blockCounts[plan.parityLocation(for: shardIndex).block] += 1
        }
        let added = packet.payload.count
        storedBytes += added
        packetsReceived += 1
        if !complete, allBlocksComplete {
            complete = true
            completedAtUs = arrivalUs
        }
        return added
    }

    func assembleBytes() throws -> Data {
        if dataShardsReceived == plan.dataShards {
            return try assembleZeroLoss()
        }
        return try assembleWithRecovery()
    }

    private func assembleZeroLoss() throws -> Data {
        var out = Data(capacity: plan.frameBytes)
        var remaining = plan.frameBytes
        for shard in dataShards where remaining > 0 {
            guard let shard else { throw ShardRebuildError.insufficientShards }
            let count = min(remaining, shard.count)
            if count == shard.count {
                out.append(shard)
            } else {
                out.append(shard.prefix(count))
            }
            remaining -= count
        }
        return out
    }

    private func assembleWithRecovery() throws -> Data {
        var rebuiltShards = [[UInt8]](repeating: [], count: plan.dataShards)
        var parityByBlock = [[Int: [UInt8]]](repeating: [:], count: plan.blocks)
        for (shardIndex, shard) in parityShards {
            let loc = plan.parityLocation(for: shardIndex)
            parityByBlock[loc.block][loc.row] = [UInt8](shard)
        }
        for blockIndex in 0 ..< plan.blocks {
            let blockSize = plan.blockData[blockIndex]
            var dataHave: [Int: [UInt8]] = [:]
            dataHave.reserveCapacity(blockSize)
            for position in 0 ..< blockSize {
                let globalIndex = plan.dataShardIndex(block: blockIndex, position: position)
                if let shard = dataShards[globalIndex] {
                    dataHave[position] = [UInt8](shard)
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
