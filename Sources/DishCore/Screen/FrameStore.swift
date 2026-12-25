// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// A reassembled video frame ready for the decoder.
package struct AssembledFrame: Equatable, Sendable {
    package let frame: UInt32
    package let refFrame: UInt32
    package let isKeyframe: Bool
    package let sendTimeUs: UInt32
    package let captureAgeUs: UInt32
    package let completedAtUs: UInt64
    package let bytes: Data

    package init(
        frame: UInt32,
        refFrame: UInt32,
        isKeyframe: Bool,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        completedAtUs: UInt64,
        bytes: Data
    ) {
        self.frame = frame
        self.refFrame = refFrame
        self.isKeyframe = isKeyframe
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        self.completedAtUs = completedAtUs
        self.bytes = bytes
    }
}

/// GAP information for a REPORT packet when an incomplete frame turns late.
package struct FrameGap: Equatable, Sendable {
    package let frame: UInt32
    /// Needed shards per block, or empty when zero datagrams of `frame` arrived.
    package let needed: [UInt8]

    package init(frame: UInt32, needed: [UInt8]) {
        self.frame = frame
        self.needed = needed
    }
}

/// Reassembles VIDEO shards per block with Cauchy Reed-Solomon recovery,
/// schedules decodable frames in frame order, tracks late frames for GAP
/// reports, maintains `ackFrame`/`ackMask` and the 4-frame `timing` ring
/// (`satellite/docs/contract.md`, "What a viewer does with frames").
package struct FrameStore: Sendable {
    package static let lateThresholdUs: UInt64 = 1000
    package static let lossWindowUs: UInt64 = 1_000_000

    private struct BlockState {
        let dataCount: Int
        var dataHave: [Int: [UInt8]] = [:]
        var parityHave: [Int: [UInt8]] = [:]

        var shardCount: Int {
            dataHave.count + parityHave.count
        }

        var isComplete: Bool {
            shardCount >= dataCount
        }

        var neededCount: UInt8 {
            UInt8(clamping: max(0, dataCount - shardCount))
        }
    }

    private struct FrameEntry {
        let frame: UInt32
        let refFrame: UInt32
        let isKeyframe: Bool
        let plan: ShardPlan
        let sendTimeUs: UInt32
        let captureAgeUs: UInt32
        let firstArrivalUs: UInt64
        var packetsReceived = 0
        var blocks: [BlockState]
        var complete = false
        var completedAtUs: UInt64 = 0
        var newerSeenAtUs: UInt64?

        init(packet: MediaVideoPacket, plan: ShardPlan, arrivalUs: UInt64) {
            frame = packet.frame
            refFrame = packet.refFrame
            isKeyframe = packet.isKeyframe
            self.plan = plan
            sendTimeUs = packet.sendTimeUs
            captureAgeUs = packet.captureAgeUs
            firstArrivalUs = arrivalUs
            blocks = plan.blockData.map { BlockState(dataCount: $0) }
        }

        mutating func addShard(_ packet: MediaVideoPacket, arrivalUs: UInt64) -> Bool {
            let shardIndex = Int(packet.shard)
            let bytes = [UInt8](packet.payload)
            if shardIndex < plan.dataShards {
                let loc = plan.dataLocation(for: shardIndex)
                if blocks[loc.block].dataHave[loc.position] != nil {
                    return false
                }
                blocks[loc.block].dataHave[loc.position] = bytes
            } else {
                let loc = plan.parityLocation(for: shardIndex)
                if blocks[loc.block].parityHave[loc.row] != nil {
                    return false
                }
                blocks[loc.block].parityHave[loc.row] = bytes
            }
            packetsReceived += 1
            if !complete, blocks.allSatisfy(\.isComplete) {
                complete = true
                completedAtUs = arrivalUs
            }
            return true
        }

        func assembleBytes() throws -> Data {
            var rebuiltShards = [[UInt8]](repeating: [], count: plan.dataShards)
            for (blockIndex, block) in blocks.enumerated() {
                let recovered = try ShardRebuild.rebuildBlock(
                    blockSize: block.dataCount,
                    shardSize: plan.shardSize,
                    dataHave: block.dataHave,
                    parityHave: block.parityHave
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

    private struct LossSample {
        let arrivalUs: UInt64
        let runLength: UInt16
    }

    private var frames: [UInt32: FrameEntry] = [:]
    private var submittedFrames: Set<UInt32> = []
    private var droppedBelow: UInt32 = 0
    private var unseenDeadlines: [UInt32: UInt64] = [:]
    private var lossSamples: [LossSample] = []
    private var highestPacketSeen: UInt64 = 0
    private var hasSeenPacket = false

    package private(set) var ackFrame: UInt32 = 0
    package private(set) var ackMask: UInt32 = 0
    package private(set) var highestFrame: UInt32 = 0
    package private(set) var completedFramesCount: UInt64 = 0
    package private(set) var needKeyframe = true
    package private(set) var recentTimings: [MediaReportTiming] = []
    package private(set) var hasEcho = false
    package private(set) var echoSendTimeUs: UInt32 = 0
    package private(set) var echoArrivalUs: UInt64 = 0
    package private(set) var receivedPackets: UInt64 = 0

    package init() {}

    /// Records every accepted datagram's packet number for loss-run and packet stats.
    package mutating func recordAcceptedPacket(packetNumber: UInt64, arrivalUs: UInt64) {
        receivedPackets &+= 1
        if !hasSeenPacket {
            hasSeenPacket = true
            highestPacketSeen = packetNumber
            return
        }
        if packetNumber > highestPacketSeen {
            let gap = packetNumber - highestPacketSeen - 1
            if gap > 0 {
                lossSamples.append(LossSample(arrivalUs: arrivalUs, runLength: saturateU16(gap)))
            }
            highestPacketSeen = packetNumber
        }
        pruneLossSamples(nowUs: arrivalUs)
    }

    /// Updates echo fields from any accepted VIDEO, AUDIO or IDLE datagram.
    package mutating func recordEcho(sendTimeUs: UInt32, arrivalUs: UInt64) {
        hasEcho = true
        echoSendTimeUs = sendTimeUs
        echoArrivalUs = arrivalUs
    }

    package var highestPacketLow32: UInt32 {
        UInt32(truncatingIfNeeded: highestPacketSeen)
    }

    package var receivedPacketsLow32: UInt32 {
        UInt32(truncatingIfNeeded: receivedPackets)
    }

    /// Longest run of missing packet numbers observed within the last second.
    package mutating func maxLossRun(nowUs: UInt64) -> UInt16 {
        pruneLossSamples(nowUs: nowUs)
        return lossSamples.map(\.runLength).max() ?? 0
    }

    /// Hold time from most recent echo arrival to `nowUs`, or `0xFFFF` if nothing to echo.
    package func echoHoldUs(nowUs: UInt64) -> UInt16 {
        guard hasEcho else { return MediaFlags.nothingToEcho }
        let delta = nowUs >= echoArrivalUs ? (nowUs - echoArrivalUs) : 0
        return saturateU16(delta)
    }

    /// Ingests one validated VIDEO packet and returns any frames newly decodable in order.
    package mutating func ingestVideo(_ packet: MediaVideoPacket, arrivalUs: UInt64) -> [AssembledFrame] {
        recordEcho(sendTimeUs: packet.sendTimeUs, arrivalUs: arrivalUs)
        if packet.frame > highestFrame {
            highestFrame = packet.frame
        }
        markOlderFramesSeenNewer(below: packet.frame, arrivalUs: arrivalUs)
        unseenDeadlines.removeValue(forKey: packet.frame)
        guard packet.frame > droppedBelow, !submittedFrames.contains(packet.frame), let plan = ShardPlan(
            frameBytes: Int(packet.frameBytes),
            dataShards: Int(packet.dataShards)
        ) else {
            return []
        }
        var entry = frames[packet.frame] ?? FrameEntry(packet: packet, plan: plan, arrivalUs: arrivalUs)
        let wasComplete = entry.complete
        _ = entry.addShard(packet, arrivalUs: arrivalUs)
        if !wasComplete, entry.complete {
            completedFramesCount += 1
            recordTiming(for: entry)
        }
        frames[packet.frame] = entry
        return drainDecodable()
    }

    /// Ingests an IDLE packet (`newestFrame` proves all datagrams up to it have left the host).
    package mutating func ingestIdle(_ packet: MediaIdlePacket, arrivalUs: UInt64) {
        recordEcho(sendTimeUs: packet.sendTimeUs, arrivalUs: arrivalUs)
        if packet.newestFrame > highestFrame {
            highestFrame = packet.newestFrame
        }
        guard packet.newestFrame > 0 else { return }
        markOlderFramesSeenNewer(through: packet.newestFrame, arrivalUs: arrivalUs)
    }

    /// Records that `frame`'s picture left the decoder, updating `ackFrame`, `ackMask`,
    /// and clearing `needKeyframe` once a keyframe leaves the decoder.
    package mutating func markPictureDecoded(frame: UInt32, isKeyframe: Bool) {
        if isKeyframe {
            needKeyframe = false
        }
        guard frame > 0 else { return }
        if ackFrame == 0 {
            ackFrame = frame
            ackMask = 0
            return
        }
        if frame > ackFrame {
            let shift = frame - ackFrame
            let shifted = shift >= 32 ? 0 : (ackMask << shift)
            let prevBit: UInt32 = shift <= 32 ? (UInt32(1) << (shift - 1)) : 0
            ackMask = shifted | prevBit
            ackFrame = frame
        } else if frame < ackFrame {
            let diff = ackFrame - frame
            if diff <= 32 {
                ackMask |= UInt32(1) << (diff - 1)
            }
        }
    }

    /// Called on decoder error or reset: decoder holds no reference frames until next keyframe.
    package mutating func resetDecoder() {
        submittedFrames.removeAll(keepingCapacity: true)
        needKeyframe = true
    }

    /// Oldest incomplete (or completely unseen) frame that has been late for >= 1,000 µs.
    package func lateGap(nowUs: UInt64) -> FrameGap? {
        let lowerBound = max(droppedBelow, ackFrame) + 1
        guard highestFrame >= lowerBound else { return nil }
        for frameNumber in lowerBound ... highestFrame {
            if submittedFrames.contains(frameNumber) {
                continue
            }
            if let entry = frames[frameNumber] {
                guard !entry.complete,
                      let since = entry.newerSeenAtUs,
                      nowUs >= since + Self.lateThresholdUs else { continue }
                let needed = entry.blocks.map(\.neededCount)
                return FrameGap(frame: frameNumber, needed: needed)
            }
            if let since = unseenDeadlines[frameNumber], nowUs >= since + Self.lateThresholdUs {
                return FrameGap(frame: frameNumber, needed: [])
            }
        }
        return nil
    }

    private mutating func markOlderFramesSeenNewer(below frame: UInt32, arrivalUs: UInt64) {
        guard frame > 1 else { return }
        markOlderFramesSeenNewer(through: frame - 1, arrivalUs: arrivalUs)
    }

    private mutating func markOlderFramesSeenNewer(through limit: UInt32, arrivalUs: UInt64) {
        for key in frames.keys where key <= limit {
            if frames[key]?.complete == false, frames[key]?.newerSeenAtUs == nil {
                frames[key]?.newerSeenAtUs = arrivalUs
            }
        }
        let lowerBound = max(droppedBelow, ackFrame) + 1
        guard limit >= lowerBound else { return }
        let cap = min(limit, lowerBound + 64)
        for missing in lowerBound ... cap where !submittedFrames.contains(missing) && frames[missing] == nil {
            if unseenDeadlines[missing] == nil {
                unseenDeadlines[missing] = arrivalUs
            }
        }
    }

    private mutating func drainDecodable() -> [AssembledFrame] {
        var ready: [AssembledFrame] = []
        let sortedKeys = frames.keys.sorted()
        for key in sortedKeys {
            guard let entry = frames[key], entry.complete else { continue }
            let canDecode = entry.isKeyframe || (entry.refFrame != 0 && submittedFrames.contains(entry.refFrame))
            guard canDecode else { continue }
            dropOlderThan(entry.frame)
            frames.removeValue(forKey: entry.frame)
            if let bytes = try? entry.assembleBytes() {
                submittedFrames.insert(entry.frame)
                ready.append(AssembledFrame(
                    frame: entry.frame,
                    refFrame: entry.refFrame,
                    isKeyframe: entry.isKeyframe,
                    sendTimeUs: entry.sendTimeUs,
                    captureAgeUs: entry.captureAgeUs,
                    completedAtUs: entry.completedAtUs,
                    bytes: bytes
                ))
            }
        }
        return ready
    }

    private mutating func dropOlderThan(_ frame: UInt32) {
        if frame > 1 {
            droppedBelow = max(droppedBelow, frame - 1)
        }
        for key in frames.keys where key < frame {
            frames.removeValue(forKey: key)
        }
        for key in unseenDeadlines.keys where key < frame {
            unseenDeadlines.removeValue(forKey: key)
        }
    }

    private mutating func recordTiming(for entry: FrameEntry) {
        let span = entry.completedAtUs >= entry.firstArrivalUs ? (entry.completedAtUs - entry.firstArrivalUs) : 0
        let timing = MediaReportTiming(
            frame: entry.frame,
            firstArrivalUs: UInt32(truncatingIfNeeded: entry.firstArrivalUs),
            spanUs: saturateU16(span),
            packets: saturateU16(entry.packetsReceived)
        )
        recentTimings.insert(timing, at: 0)
        if recentTimings.count > MediaFlags.maxReportTimings {
            recentTimings.removeLast()
        }
    }

    private mutating func pruneLossSamples(nowUs: UInt64) {
        let cutoff = nowUs >= Self.lossWindowUs ? (nowUs - Self.lossWindowUs) : 0
        lossSamples.removeAll { $0.arrivalUs < cutoff }
    }
}
