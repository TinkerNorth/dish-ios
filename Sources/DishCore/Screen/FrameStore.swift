// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// A reassembled video frame ready for the decoder.
package struct AssembledFrame: Equatable, Sendable {
    package let frame: UInt32
    package let refFrame: UInt32
    package let isKeyframe: Bool
    package let isHdr10: Bool
    package let capture10us: UInt16
    package let encode10us: UInt16
    package let sendTimeUs: UInt32
    package let captureAgeUs: UInt32
    package let completedAtUs: UInt64
    package let bytes: Data

    package var captureUs: UInt32 {
        UInt32(capture10us) * 10
    }

    package var encodeUs: UInt32 {
        UInt32(encode10us) * 10
    }

    package init(
        frame: UInt32,
        refFrame: UInt32,
        isKeyframe: Bool,
        isHdr10: Bool = false,
        capture10us: UInt16 = 0,
        encode10us: UInt16 = 0,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        completedAtUs: UInt64,
        bytes: Data
    ) {
        self.frame = frame
        self.refFrame = refFrame
        self.isKeyframe = isKeyframe
        self.isHdr10 = isHdr10
        self.capture10us = capture10us
        self.encode10us = encode10us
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
    package static let maxBufferedFrames = 16
    package static let maxBufferedBytes = 16 * 1024 * 1024
    private static let maxUnseenTracked: UInt32 = 64
    private static let submittedRetentionWindow: UInt32 = 64

    private struct LossSample {
        let arrivalUs: UInt64
        let runLength: UInt16
    }

    private var frames: [UInt32: FrameEntry] = [:]
    private var bufferedBytes = 0
    private var submittedFrames: Set<UInt32> = []
    private var droppedBelow: UInt32 = 0
    private var unseenDeadlines: [UInt32: UInt64] = [:]
    private var lossSamples: [LossSample] = []
    private var highestPacketSeen: UInt64 = 0
    private var hasSeenPacket = false

    package private(set) var maxFrameBytes: Int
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

    package init(maxFrameBytes: Int = ShardPlan.maxFrameBytes) {
        self.maxFrameBytes = Self.clampedMaxFrameBytes(maxFrameBytes)
    }

    package var bufferedFrameCount: Int {
        frames.count
    }

    package var bufferedByteCount: Int {
        bufferedBytes
    }

    package var trackedSubmittedCount: Int {
        submittedFrames.count
    }

    /// Clears video frame reassembly state (e.g. when video is toggled dynamically
    /// on an existing stream) while keeping datagram counters and echo state intact.
    package mutating func resetVideoState(maxFrameBytes: Int) {
        self.maxFrameBytes = Self.clampedMaxFrameBytes(maxFrameBytes)
        frames.removeAll(keepingCapacity: true)
        bufferedBytes = 0
        submittedFrames.removeAll(keepingCapacity: true)
        droppedBelow = 0
        unseenDeadlines.removeAll(keepingCapacity: true)
        ackFrame = 0
        ackMask = 0
        highestFrame = 0
        needKeyframe = true
        recentTimings.removeAll(keepingCapacity: true)
    }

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
        guard let plan = validatedPlan(for: packet) else { return [] }
        if let existing = frames[packet.frame] {
            guard existing.matches(packet) else { return [] }
        }
        if packet.frame > highestFrame {
            highestFrame = packet.frame
        }
        markOlderFramesSeenNewer(below: packet.frame, arrivalUs: arrivalUs)
        unseenDeadlines.removeValue(forKey: packet.frame)
        guard packet.frame > droppedBelow, !submittedFrames.contains(packet.frame) else {
            return []
        }
        // Detach the entry from the dictionary before mutating so `dataShards`
        // keeps refcount == 1 and avoids per-shard Copy-on-Write clones.
        var entry: FrameEntry
        if let existing = frames.removeValue(forKey: packet.frame) {
            entry = existing
        } else {
            guard prepareSlotForNewFrame(packet.frame) else { return [] }
            entry = FrameEntry(packet: packet, plan: plan, arrivalUs: arrivalUs)
        }
        let wasComplete = entry.complete
        bufferedBytes += entry.addShard(packet, arrivalUs: arrivalUs)
        if !wasComplete, entry.complete {
            completedFramesCount += 1
            recordTiming(for: entry)
        }
        frames[packet.frame] = entry
        enforceByteBudget(keeping: packet.frame)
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
        } else if frame > ackFrame {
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
        pruneSubmittedFrames()
    }

    /// Called on decoder error or reset: decoder holds no reference frames until next keyframe.
    package mutating func resetDecoder() {
        submittedFrames.removeAll(keepingCapacity: true)
        needKeyframe = true
    }

    /// Oldest incomplete (or completely unseen) frame that has been late for >= 1,000 µs.
    package func lateGap(nowUs: UInt64) -> FrameGap? {
        guard let lowerBound = nextExpectedFrame, highestFrame >= lowerBound else { return nil }
        var candidates: [UInt32] = []
        candidates.reserveCapacity(frames.count + unseenDeadlines.count)
        for key in frames.keys where key >= lowerBound && !submittedFrames.contains(key) {
            candidates.append(key)
        }
        for key in unseenDeadlines.keys where key >= lowerBound && frames[key] == nil && !submittedFrames.contains(key) {
            candidates.append(key)
        }
        candidates.sort()
        for frameNumber in candidates {
            if let entry = frames[frameNumber] {
                guard !entry.complete,
                      let since = entry.newerSeenAtUs,
                      Self.elapsed(nowUs, since: since) >= Self.lateThresholdUs else { continue }
                return FrameGap(frame: frameNumber, needed: entry.neededPerBlock)
            }
            if let since = unseenDeadlines[frameNumber], Self.elapsed(nowUs, since: since) >= Self.lateThresholdUs {
                return FrameGap(frame: frameNumber, needed: [])
            }
        }
        return nil
    }

    private var nextExpectedFrame: UInt32? {
        let floor = max(droppedBelow, ackFrame)
        guard floor < UInt32.max else { return nil }
        return floor + 1
    }
}

private extension FrameStore {

    func validatedPlan(for packet: MediaVideoPacket) -> ShardPlan? {
        guard packet.frame > 0,
              Int(packet.frameBytes) <= maxFrameBytes,
              let plan = ShardPlan(frameBytes: Int(packet.frameBytes), dataShards: Int(packet.dataShards)),
              let expectedLen = plan.expectedShardLength(for: Int(packet.shard)),
              packet.payload.count == expectedLen else
        {
            return nil
        }
        return plan
    }

    private mutating func prepareSlotForNewFrame(_ incomingFrame: UInt32) -> Bool {
        while frames.count >= Self.maxBufferedFrames {
            guard let oldest = frames.keys.min() else { break }
            if incomingFrame <= oldest {
                return false
            }
            evictFrame(oldest)
        }
        return true
    }

    private mutating func enforceByteBudget(keeping activeFrame: UInt32) {
        while bufferedBytes > Self.maxBufferedBytes {
            guard let oldest = frames.keys.filter({ $0 != activeFrame }).min() else { break }
            evictFrame(oldest)
        }
    }

    private mutating func evictFrame(_ key: UInt32) {
        if let removed = frames.removeValue(forKey: key) {
            bufferedBytes = max(0, bufferedBytes - removed.storedBytes)
        }
        unseenDeadlines.removeValue(forKey: key)
        droppedBelow = max(droppedBelow, key)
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
        guard let lowerBound = nextExpectedFrame, limit >= lowerBound else { return }
        let (upper, overflow) = lowerBound.addingReportingOverflow(Self.maxUnseenTracked - 1)
        let cap = overflow ? limit : min(limit, upper)
        for missing in lowerBound ... cap where !submittedFrames.contains(missing) && frames[missing] == nil {
            if unseenDeadlines[missing] == nil {
                unseenDeadlines[missing] = arrivalUs
            }
        }
        pruneUnseenDeadlines(below: lowerBound)
    }

    private mutating func pruneUnseenDeadlines(below lowerBound: UInt32) {
        for key in Array(unseenDeadlines.keys) where key < lowerBound {
            unseenDeadlines.removeValue(forKey: key)
        }
        while unseenDeadlines.count > Int(Self.maxUnseenTracked) {
            guard let newest = unseenDeadlines.keys.max() else { break }
            unseenDeadlines.removeValue(forKey: newest)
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
            if let removed = frames.removeValue(forKey: entry.frame) {
                bufferedBytes = max(0, bufferedBytes - removed.storedBytes)
            }
            if let bytes = try? entry.assembleBytes() {
                submittedFrames.insert(entry.frame)
                ready.append(AssembledFrame(
                    frame: entry.frame,
                    refFrame: entry.refFrame,
                    isKeyframe: entry.isKeyframe,
                    isHdr10: entry.isHdr10,
                    capture10us: entry.capture10us,
                    encode10us: entry.encode10us,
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
        for key in Array(frames.keys) where key < frame {
            if let removed = frames.removeValue(forKey: key) {
                bufferedBytes = max(0, bufferedBytes - removed.storedBytes)
            }
        }
        for key in Array(unseenDeadlines.keys) where key < frame {
            unseenDeadlines.removeValue(forKey: key)
        }
        pruneSubmittedFrames()
    }

    private mutating func pruneSubmittedFrames() {
        let watermark = max(ackFrame, droppedBelow)
        guard watermark > Self.submittedRetentionWindow else { return }
        let floor = watermark - Self.submittedRetentionWindow
        submittedFrames = submittedFrames.filter { $0 >= floor }
    }

    private mutating func recordTiming(for entry: FrameEntry) {
        let span = Self.elapsed(entry.completedAtUs, since: entry.firstArrivalUs)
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

    private static func clampedMaxFrameBytes(_ limit: Int) -> Int {
        guard limit > 0 else { return ShardPlan.maxFrameBytes }
        return min(limit, ShardPlan.maxFrameBytes)
    }

    private static func elapsed(_ nowUs: UInt64, since startUs: UInt64) -> UInt64 {
        nowUs >= startUs ? (nowUs - startUs) : 0
    }
}
