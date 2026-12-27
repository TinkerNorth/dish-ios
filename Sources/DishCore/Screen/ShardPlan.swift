// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// How a video frame is split into data shards and interleaved Reed-Solomon
/// blocks (`satellite/docs/contract.md`, "Frames, shards and parity").
/// Pure value type with zero heap allocations: per-block counts are computed in
/// O(1) arithmetic rather than storing a heap-allocated `[Int]` array.
package struct ShardPlan: Equatable, Sendable {
    package static let videoHeaderBytes = 32
    package static let videoOverheadBytes = MediaCrypto.clearHeaderBytes + videoHeaderBytes + MediaCrypto.authTagBytes
    package static let shardLimitStart = MediaCrypto.defaultDatagramBytes - videoOverheadBytes
    package static let shardLimitProbed = MediaCrypto.maxDatagramBytes - videoOverheadBytes
    package static let maxDataShards = 4096
    package static let maxBlockDataShards = 128
    package static let maxBlocks = maxDataShards / maxBlockDataShards
    package static let maxFrameBytes = maxDataShards * shardLimitStart

    package let frameBytes: Int
    package let dataShards: Int
    package let shardSize: Int
    package let blocks: Int

    /// Sender-side plan from `frameBytes` and `shardLimit` (1140 or up to 1412).
    @inlinable
    package init?(frameBytes: Int, shardLimit: Int) {
        guard frameBytes >= 1, shardLimit >= 1 else { return nil }
        let count = (frameBytes + shardLimit - 1) / shardLimit
        self.init(frameBytes: frameBytes, dataShards: count)
    }

    /// Receiver-side plan from the VIDEO header's `frameBytes` and `dataShards`.
    @inlinable
    package init?(frameBytes: Int, dataShards: Int) {
        guard frameBytes >= 1,
              frameBytes <= Self.maxFrameBytes,
              dataShards >= 1,
              dataShards <= Self.maxDataShards else { return nil }
        let size = (frameBytes + dataShards - 1) / dataShards
        guard size >= 1,
              size <= Self.shardLimitProbed,
              (dataShards - 1) * size < frameBytes else { return nil }
        let blockCount = (dataShards + Self.maxBlockDataShards - 1) / Self.maxBlockDataShards
        self.frameBytes = frameBytes
        self.dataShards = dataShards
        shardSize = size
        blocks = blockCount
    }

    /// Number of data shards assigned to interleaved block `block` in O(1) math.
    @inlinable
    package func blockDataCount(for block: Int) -> Int {
        (dataShards - block + blocks - 1) / blocks
    }

    /// Cold/test convenience returning per-block data shard counts.
    package var blockData: [Int] {
        (0 ..< blocks).map { blockDataCount(for: $0) }
    }

    /// Expected byte length for shard `index`, or nil if `index` is out of range.
    @inlinable
    package func expectedShardLength(for shardIndex: Int) -> Int? {
        guard shardIndex >= 0 else { return nil }
        if shardIndex < dataShards {
            if shardIndex == dataShards - 1 {
                return frameBytes - (dataShards - 1) * shardSize
            }
            return shardSize
        }
        let parity = parityLocation(for: shardIndex)
        guard parity.row <= 255 - blockDataCount(for: parity.block) else { return nil }
        return shardSize
    }

    /// Maps data shard `i` (`0 ..< dataShards`) to `(block, position)`.
    @inlinable
    package func dataLocation(for shardIndex: Int) -> (block: Int, position: Int) {
        (block: shardIndex % blocks, position: shardIndex / blocks)
    }

    /// Maps parity shard `K + p` (`shardIndex >= dataShards`) to `(block, row)`.
    @inlinable
    package func parityLocation(for shardIndex: Int) -> (block: Int, row: Int) {
        let parityIndex = shardIndex - dataShards
        return (block: parityIndex % blocks, row: parityIndex / blocks)
    }

    /// Global data shard index for `(block, position)`.
    @inlinable
    package func dataShardIndex(block: Int, position: Int) -> Int {
        position * blocks + block
    }

    /// Global parity shard index `K + row * B + block`.
    @inlinable
    package func parityShardIndex(block: Int, row: Int) -> Int {
        dataShards + row * blocks + block
    }

    /// Cuts `frame` (`frame.count == frameBytes`) into `dataShards` slices.
    package func cutFrame(_ frame: Data) -> [[UInt8]] {
        let bytes = [UInt8](frame)
        return (0 ..< dataShards).map { index in
            let start = index * shardSize
            let end = min(start + shardSize, bytes.count)
            return Array(bytes[start ..< end])
        }
    }

    /// Builds every shard of a first flight in sending order: data, then parity.
    package func flightShards(frame: Data, parityShards: Int) -> [[UInt8]] {
        let data = cutFrame(frame)
        let byBlock = (0 ..< blocks).map { block in
            stride(from: block, to: dataShards, by: blocks).map { data[$0] }
        }
        let parity = (0 ..< parityShards).map { parityIndex in
            GF256.parityRow(
                dataShards: byBlock[parityIndex % blocks],
                shardSize: shardSize,
                row: parityIndex / blocks
            )
        }
        return data + parity
    }

    /// One repair shard entry produced for a GAP report.
    package struct RepairShard: Equatable, Sendable {
        package let shard: Int
        package let block: Int
        package let row: Int
        package let bytes: [UInt8]
    }

    /// Builds fresh REPAIR parity shards after the rows carried by `parityShards`.
    /// An empty `needed` means the viewer saw nothing of the frame (`blockData`).
    package func repairShards(frame: Data, parityShards: Int, needed: [Int]) -> [RepairShard] {
        let data = cutFrame(frame)
        let counts = needed.isEmpty ? blockData : needed
        var out: [RepairShard] = []
        for block in 0 ..< blocks {
            let blockShards = stride(from: block, to: dataShards, by: blocks).map { data[$0] }
            let carried = stride(from: block, to: parityShards, by: blocks).reduce(0) { count, _ in count + 1 }
            let count = block < counts.count ? counts[block] : 0
            for row in carried ..< (carried + count) {
                let bytes = GF256.parityRow(dataShards: blockShards, shardSize: shardSize, row: row)
                out.append(RepairShard(shard: parityShardIndex(block: block, row: row), block: block, row: row, bytes: bytes))
            }
        }
        return out
    }
}
