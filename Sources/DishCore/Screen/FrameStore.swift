// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Metadata for a zero-copy reassembled video frame borrowed directly from
/// `FrameStore`'s preallocated slab without allocating `Data`.
package struct AssembledFrameHeader: Equatable, Sendable {
    package let frame: UInt32
    package let refFrame: UInt32
    package let isKeyframe: Bool
    package let isHdr10: Bool
    package let isChroma444: Bool
    package let capture10us: UInt16
    package let encode10us: UInt16
    package let sendTimeUs: UInt32
    package let captureAgeUs: UInt32
    package let completedAtUs: UInt64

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
        isChroma444: Bool = false,
        capture10us: UInt16 = 0,
        encode10us: UInt16 = 0,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        completedAtUs: UInt64
    ) {
        self.frame = frame
        self.refFrame = refFrame
        self.isKeyframe = isKeyframe
        self.isHdr10 = isHdr10
        self.isChroma444 = isChroma444
        self.capture10us = capture10us
        self.encode10us = encode10us
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        self.completedAtUs = completedAtUs
    }
}

/// A reassembled video frame ready for the decoder.
package struct AssembledFrame: Equatable, Sendable {
    package let frame: UInt32
    package let refFrame: UInt32
    package let isKeyframe: Bool
    package let isHdr10: Bool
    package let isChroma444: Bool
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
        isChroma444: Bool = false,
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
        self.isChroma444 = isChroma444
        self.capture10us = capture10us
        self.encode10us = encode10us
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        self.completedAtUs = completedAtUs
        self.bytes = bytes
    }

    package init(header: AssembledFrameHeader, bytes: Data) {
        self.init(
            frame: header.frame,
            refFrame: header.refFrame,
            isKeyframe: header.isKeyframe,
            isHdr10: header.isHdr10,
            isChroma444: header.isChroma444,
            capture10us: header.capture10us,
            encode10us: header.encode10us,
            sendTimeUs: header.sendTimeUs,
            captureAgeUs: header.captureAgeUs,
            completedAtUs: header.completedAtUs,
            bytes: bytes
        )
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

/// Reassembles VIDEO shards per block with Cauchy Reed-Solomon recovery using
/// a fixed 16-slot preallocated slab pool (zero CoW cloning, zero per-shard
/// heap allocations on steady-state ingest), schedules decodable frames in
/// frame order, tracks late frames for GAP reports, maintains `ackFrame` /
/// `ackMask`, and records the 4-frame `timing` ring.
package struct FrameStore: Sendable {
    package static let lateThresholdUs: UInt64 = 1000
    package static let lossWindowUs: UInt64 = 1_000_000
    package static let maxBufferedFrames = 16
    package static let maxBufferedBytes = 16 * 1024 * 1024
    static let maxUnseenTracked: UInt32 = 64
    static let submittedRetentionWindow: UInt32 = 64
    static let maxLossSamples = 128

    struct LossSample: Sendable {
        var arrivalUs: UInt64 = 0
        var runLength: UInt16 = 0
    }

    struct UnseenDeadline: Sendable {
        var frame: UInt32 = 0
        var seenAtUs: UInt64 = 0
    }

    /// Fixed 16-slot preallocated frame slab pool mutated in place.
    var slots: [FrameSlab]
    var activeSlotCount = 0
    var bufferedBytes = 0
    /// Preallocated sorted slot-index scratch buffer (capacity 16).
    var orderScratch: [Int]
    /// Fixed preallocated sliding ring of submitted frame ids (`<= 65` entries).
    var submittedList: [UInt32]
    var droppedBelow: UInt32 = 0
    /// Fixed preallocated array of unseen frame deadlines (`<= 64` entries).
    var unseenDeadlines: [UnseenDeadline]
    /// Fixed preallocated circular buffer of packet-loss runs.
    var lossRing: [LossSample]
    var lossHead = 0
    var lossCount = 0
    var highestPacketSeen: UInt64 = 0
    var hasSeenPacket = false

    package var maxFrameBytes: Int
    package var ackFrame: UInt32 = 0
    package var ackMask: UInt32 = 0
    package var highestFrame: UInt32 = 0
    package var completedFramesCount: UInt64 = 0
    package var needKeyframe = true
    package var recentTimings: [MediaReportTiming] = []
    package var hasEcho = false
    package var echoSendTimeUs: UInt32 = 0
    package var echoArrivalUs: UInt64 = 0
    package var receivedPackets: UInt64 = 0

    package init(maxFrameBytes: Int = ShardPlan.maxFrameBytes) {
        self.maxFrameBytes = Self.clampedMaxFrameBytes(maxFrameBytes)
        slots = (0 ..< Self.maxBufferedFrames).map { _ in FrameSlab() }
        orderScratch = []
        orderScratch.reserveCapacity(Self.maxBufferedFrames)
        submittedList = []
        submittedList.reserveCapacity(Int(Self.submittedRetentionWindow) + 16)
        unseenDeadlines = []
        unseenDeadlines.reserveCapacity(Int(Self.maxUnseenTracked) + 4)
        lossRing = [LossSample](repeating: LossSample(), count: Self.maxLossSamples)
        recentTimings.reserveCapacity(MediaFlags.maxReportTimings + 1)
    }

    package var bufferedFrameCount: Int {
        activeSlotCount
    }

    /// True while any active slot is awaiting shards or an unseen frame gap is pending,
    /// allowing `ScreenMediaClient` to tighten its `poll()` timeout from 20 ms to 1 ms.
    package var hasIncompleteFrames: Bool {
        if !unseenDeadlines.isEmpty {
            return true
        }
        var idx = 0
        while idx < slots.count {
            if slots[idx].active, !slots[idx].complete {
                return true
            }
            idx += 1
        }
        return false
    }

    package var bufferedByteCount: Int {
        bufferedBytes
    }

    package var trackedSubmittedCount: Int {
        submittedList.count
    }

    package var maxDataSlabCapacityBytes: Int {
        slots.map(\.dataSlab.count).max() ?? 0
    }

    package var maxParitySlabCapacityBytes: Int {
        slots.map(\.paritySlab.count).max() ?? 0
    }

    /// Clears video frame reassembly state while preserving steady-state slabs
    /// and trimming any slabs that grew past the 512 KB / 64 KB retained ceiling
    /// on cold reset/teardown (`ERR-WIRE-16`, `APP-EDGE-24`).
    package mutating func resetVideoState(maxFrameBytes: Int) {
        self.maxFrameBytes = Self.clampedMaxFrameBytes(maxFrameBytes)
        for idx in 0 ..< slots.count {
            if slots[idx].active {
                slots[idx].deactivate()
            }
            slots[idx].trimOversizedSlabs()
        }
        activeSlotCount = 0
        bufferedBytes = 0
        submittedList.removeAll(keepingCapacity: true)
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
                appendLossSample(LossSample(arrivalUs: arrivalUs, runLength: saturateU16(gap)))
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
        var best: UInt16 = 0
        for offset in 0 ..< lossCount {
            let idx = (lossHead + offset) % Self.maxLossSamples
            let run = lossRing[idx].runLength
            if run > best {
                best = run
            }
        }
        return best
    }

    /// Hold time from most recent echo arrival to `nowUs`, or `0xFFFF` if nothing to echo.
    package func echoHoldUs(nowUs: UInt64) -> UInt16 {
        guard hasEcho else { return MediaFlags.nothingToEcho }
        let delta = nowUs >= echoArrivalUs ? (nowUs - echoArrivalUs) : 0
        return saturateU16(delta)
    }

    /// Ingests one validated VIDEO packet and returns any frames newly decodable in order.
    package mutating func ingestVideo(_ packet: MediaVideoPacket, arrivalUs: UInt64) -> [AssembledFrame] {
        var ready: [AssembledFrame] = []
        let header = ScreenWire.VideoHeader(
            flags: packet.flags,
            capture10us: packet.capture10us,
            frame: packet.frame,
            refFrame: packet.refFrame,
            frameBytes: packet.frameBytes,
            dataShards: packet.dataShards,
            parityShards: packet.parityShards,
            shard: packet.shard,
            encode10us: packet.encode10us,
            sendTimeUs: packet.sendTimeUs,
            captureAgeUs: packet.captureAgeUs
        )
        packet.payload.withUnsafeBytes { raw in
            ingestVideo(header, payload: raw, arrivalUs: arrivalUs) { assembled in
                ready.append(assembled)
            }
        }
        return ready
    }

    /// Zero-copy VIDEO shard ingestion borrowing assembled frame bytes directly
    /// from `FrameSlab.dataSlab` with ZERO intermediate `Data` allocation.
    package mutating func ingestVideo(
        _ header: ScreenWire.VideoHeader,
        payload: UnsafeRawBufferPointer,
        arrivalUs: UInt64,
        onReadyBytes: (AssembledFrameHeader, UnsafeRawBufferPointer) -> Void
    ) {
        recordEcho(sendTimeUs: header.sendTimeUs, arrivalUs: arrivalUs)
        guard let plan = validatedPlan(for: header, payloadCount: payload.count) else { return }
        let existingIdx = slotIndex(for: header.frame)
        if let idx = existingIdx {
            guard slots[idx].matches(header: header, payloadCount: payload.count) else { return }
        }
        advanceFrameHorizon(to: header.frame, arrivalUs: arrivalUs)
        guard header.frame > droppedBelow, !isSubmitted(header.frame), let targetIdx = resolveTargetSlot(
            existingIdx: existingIdx,
            header: header,
            plan: plan,
            arrivalUs: arrivalUs
        ) else {
            return
        }
        let wasComplete = slots[targetIdx].complete
        bufferedBytes += slots[targetIdx].addShard(
            index: Int(header.shard),
            payload: payload,
            arrivalUs: arrivalUs,
            capture10us: header.capture10us,
            encode10us: header.encode10us
        )
        if !wasComplete, slots[targetIdx].complete {
            completedFramesCount += 1
            recordTiming(for: slots[targetIdx])
        }
        enforceByteBudget(keeping: header.frame)
        drainDecodableBytes(onReadyBytes: onReadyBytes)
    }

    /// Convenience wrapper emitting owned `AssembledFrame` values for callers/tests
    /// that retain frame `Data` beyond the callback scope.
    package mutating func ingestVideo(
        _ header: ScreenWire.VideoHeader,
        payload: UnsafeRawBufferPointer,
        arrivalUs: UInt64,
        onReady: (AssembledFrame) -> Void
    ) {
        ingestVideo(header, payload: payload, arrivalUs: arrivalUs) { meta, raw in
            onReady(AssembledFrame(
                frame: meta.frame,
                refFrame: meta.refFrame,
                isKeyframe: meta.isKeyframe,
                isHdr10: meta.isHdr10,
                isChroma444: meta.isChroma444,
                capture10us: meta.capture10us,
                encode10us: meta.encode10us,
                sendTimeUs: meta.sendTimeUs,
                captureAgeUs: meta.captureAgeUs,
                completedAtUs: meta.completedAtUs,
                bytes: Data(raw)
            ))
        }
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
        submittedList.removeAll(keepingCapacity: true)
        needKeyframe = true
    }

    /// Zero-allocation late-gap query writing `needed` counts into caller's
    /// preallocated buffer and returning the late frame id, or `nil` if none.
    package func writeLateGap(nowUs: UInt64, neededBuffer: inout [UInt8]) -> UInt32? {
        if !neededBuffer.isEmpty {
            neededBuffer.removeAll(keepingCapacity: true)
        }
        guard let lowerBound = nextExpectedFrame, highestFrame >= lowerBound else { return nil }
        var bestFrame: UInt32 = 0
        var bestSlotIdx = -1
        var bestIsUnseen = false
        findLateActiveSlot(lowerBound: lowerBound, nowUs: nowUs, bestFrame: &bestFrame, bestSlotIdx: &bestSlotIdx)
        findLateUnseenFrame(
            lowerBound: lowerBound,
            nowUs: nowUs,
            bestFrame: &bestFrame,
            bestSlotIdx: &bestSlotIdx,
            bestIsUnseen: &bestIsUnseen
        )
        guard bestFrame != 0 else { return nil }
        if !bestIsUnseen {
            slots[bestSlotIdx].writeNeededPerBlock(into: &neededBuffer)
        }
        return bestFrame
    }

    /// Oldest incomplete (or completely unseen) frame that has been late for >= 1,000 µs.
    package func lateGap(nowUs: UInt64) -> FrameGap? {
        var needed: [UInt8] = []
        guard let frame = writeLateGap(nowUs: nowUs, neededBuffer: &needed) else { return nil }
        return FrameGap(frame: frame, needed: needed)
    }

    var nextExpectedFrame: UInt32? {
        let floor = max(droppedBelow, ackFrame)
        guard floor < UInt32.max else { return nil }
        return floor + 1
    }
}
