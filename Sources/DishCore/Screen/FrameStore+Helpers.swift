// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

extension FrameStore {

    func validatedPlan(for header: ScreenWire.VideoHeader, payloadCount: Int) -> ShardPlan? {
        guard header.frame > 0,
              Int(header.frameBytes) <= maxFrameBytes,
              let plan = ShardPlan(frameBytes: Int(header.frameBytes), dataShards: Int(header.dataShards)),
              let expectedLen = plan.expectedShardLength(for: Int(header.shard)),
              payloadCount == expectedLen else
        {
            return nil
        }
        return plan
    }

    mutating func advanceFrameHorizon(to frame: UInt32, arrivalUs: UInt64) {
        if frame > highestFrame {
            highestFrame = frame
        }
        markOlderFramesSeenNewer(below: frame, arrivalUs: arrivalUs)
        removeUnseenDeadline(frame: frame)
    }

    mutating func resolveTargetSlot(
        existingIdx: Int?,
        header: ScreenWire.VideoHeader,
        plan: ShardPlan,
        arrivalUs: UInt64
    ) -> Int? {
        if let idx = existingIdx {
            return idx
        }
        guard let freeIdx = acquireSlot(for: header.frame) else { return nil }
        slots[freeIdx].configure(header: header, plan: plan, arrivalUs: arrivalUs)
        activeSlotCount += 1
        return freeIdx
    }

    func findLateActiveSlot(
        lowerBound: UInt32,
        nowUs: UInt64,
        bestFrame: inout UInt32,
        bestSlotIdx: inout Int
    ) {
        var idx = 0
        while idx < slots.count {
            if slots[idx].active {
                let frameNum = slots[idx].frame
                if frameNum >= lowerBound, !isSubmitted(frameNum), !slots[idx].complete,
                   let since = slots[idx].newerSeenAtUs,
                   Self.elapsed(nowUs, since: since) >= Self.lateThresholdUs,
                   bestFrame == 0 || frameNum < bestFrame
                {
                    bestFrame = frameNum
                    bestSlotIdx = idx
                }
            }
            idx += 1
        }
    }

    func findLateUnseenFrame(
        lowerBound: UInt32,
        nowUs: UInt64,
        bestFrame: inout UInt32,
        bestSlotIdx: inout Int,
        bestIsUnseen: inout Bool
    ) {
        var unseenIdx = 0
        while unseenIdx < unseenDeadlines.count {
            let entry = unseenDeadlines[unseenIdx]
            let frameNum = entry.frame
            if frameNum >= lowerBound,
               !isSubmitted(frameNum),
               slotIndex(for: frameNum) == nil,
               Self.elapsed(nowUs, since: entry.seenAtUs) >= Self.lateThresholdUs,
               bestFrame == 0 || frameNum < bestFrame
            {
                bestFrame = frameNum
                bestSlotIdx = -1
                bestIsUnseen = true
            }
            unseenIdx += 1
        }
    }

    func slotIndex(for frame: UInt32) -> Int? {
        var idx = 0
        while idx < slots.count {
            if slots[idx].active, slots[idx].frame == frame {
                return idx
            }
            idx += 1
        }
        return nil
    }

    mutating func acquireSlot(for incomingFrame: UInt32) -> Int? {
        var idx = 0
        while idx < slots.count {
            if !slots[idx].active {
                return idx
            }
            idx += 1
        }
        guard let oldestIdx = oldestActiveSlotIndex() else { return nil }
        if incomingFrame <= slots[oldestIdx].frame {
            return nil
        }
        evictSlot(oldestIdx)
        return oldestIdx
    }

    func oldestActiveSlotIndex(excluding excludedFrame: UInt32? = nil) -> Int? {
        var oldestIdx: Int?
        var oldestFrame: UInt32 = 0
        var idx = 0
        while idx < slots.count {
            if slots[idx].active {
                let candidate = slots[idx].frame
                if excludedFrame != candidate, oldestIdx == nil || candidate < oldestFrame {
                    oldestIdx = idx
                    oldestFrame = candidate
                }
            }
            idx += 1
        }
        return oldestIdx
    }

    mutating func enforceByteBudget(keeping activeFrame: UInt32) {
        while bufferedBytes > Self.maxBufferedBytes {
            guard let oldestIdx = oldestActiveSlotIndex(excluding: activeFrame) else { break }
            evictSlot(oldestIdx)
        }
    }

    mutating func evictSlot(_ idx: Int) {
        guard slots[idx].active else { return }
        let key = slots[idx].frame
        bufferedBytes = max(0, bufferedBytes - slots[idx].storedBytes)
        slots[idx].deactivate()
        activeSlotCount = max(0, activeSlotCount - 1)
        removeUnseenDeadline(frame: key)
        droppedBelow = max(droppedBelow, key)
    }

    mutating func markOlderFramesSeenNewer(below frame: UInt32, arrivalUs: UInt64) {
        guard frame > 1 else { return }
        markOlderFramesSeenNewer(through: frame - 1, arrivalUs: arrivalUs)
    }

    mutating func markOlderFramesSeenNewer(through limit: UInt32, arrivalUs: UInt64) {
        var idx = 0
        while idx < slots.count {
            if slots[idx].active, slots[idx].frame <= limit, !slots[idx].complete, slots[idx].newerSeenAtUs == nil {
                slots[idx].newerSeenAtUs = arrivalUs
            }
            idx += 1
        }
        guard let lowerBound = nextExpectedFrame, limit >= lowerBound else { return }
        let (upper, overflow) = lowerBound.addingReportingOverflow(Self.maxUnseenTracked - 1)
        let cap = overflow ? limit : min(limit, upper)
        var missing = lowerBound
        while missing <= cap {
            if !isSubmitted(missing), slotIndex(for: missing) == nil, !hasUnseenDeadline(frame: missing) {
                unseenDeadlines.append(UnseenDeadline(frame: missing, seenAtUs: arrivalUs))
            }
            if missing == cap {
                break
            }
            missing += 1
        }
        pruneUnseenDeadlines(below: lowerBound)
    }

    func hasUnseenDeadline(frame: UInt32) -> Bool {
        var idx = 0
        while idx < unseenDeadlines.count {
            if unseenDeadlines[idx].frame == frame {
                return true
            }
            idx += 1
        }
        return false
    }

    mutating func removeUnseenDeadline(frame: UInt32) {
        var idx = 0
        while idx < unseenDeadlines.count {
            if unseenDeadlines[idx].frame == frame {
                unseenDeadlines.remove(at: idx)
            } else {
                idx += 1
            }
        }
    }

    mutating func pruneUnseenDeadlines(below lowerBound: UInt32) {
        var idx = 0
        while idx < unseenDeadlines.count {
            if unseenDeadlines[idx].frame < lowerBound {
                unseenDeadlines.remove(at: idx)
            } else {
                idx += 1
            }
        }
        while unseenDeadlines.count > Int(Self.maxUnseenTracked) {
            var newestIdx = 0
            for scan in 1 ..< unseenDeadlines.count where unseenDeadlines[scan].frame > unseenDeadlines[newestIdx].frame {
                newestIdx = scan
            }
            unseenDeadlines.remove(at: newestIdx)
        }
    }

    mutating func drainDecodableBytes(onReadyBytes: (AssembledFrameHeader, UnsafeRawBufferPointer) -> Void) {
        orderScratch.removeAll(keepingCapacity: true)
        var scanIdx = 0
        while scanIdx < slots.count {
            if slots[scanIdx].active, slots[scanIdx].complete {
                orderScratch.append(scanIdx)
            }
            scanIdx += 1
        }
        guard !orderScratch.isEmpty else { return }
        sortOrderScratch()
        var orderPos = 0
        while orderPos < orderScratch.count {
            let idx = orderScratch[orderPos]
            orderPos += 1
            emitCompletedSlotIfDecodable(at: idx, onReadyBytes: onReadyBytes)
        }
    }

    private mutating func emitCompletedSlotIfDecodable(
        at idx: Int,
        onReadyBytes: (AssembledFrameHeader, UnsafeRawBufferPointer) -> Void
    ) {
        guard slots[idx].active, slots[idx].complete else { return }
        let frameNum = slots[idx].frame
        let refNum = slots[idx].refFrame
        let isKf = slots[idx].isKeyframe
        guard isKf || (refNum != 0 && isSubmitted(refNum)) else { return }
        let header = AssembledFrameHeader(
            frame: frameNum,
            refFrame: refNum,
            isKeyframe: isKf,
            isHdr10: slots[idx].isHdr10,
            isChroma444: slots[idx].isChroma444,
            capture10us: slots[idx].capture10us,
            encode10us: slots[idx].encode10us,
            sendTimeUs: slots[idx].sendTimeUs,
            captureAgeUs: slots[idx].captureAgeUs,
            completedAtUs: slots[idx].completedAtUs
        )
        let assembledOk: Bool
        do {
            try slots[idx].ensureAssembledInSlab()
            assembledOk = true
        } catch {
            assembledOk = false
        }
        dropOlderThan(frameNum)
        if assembledOk {
            recordSubmitted(frameNum)
            let frameBytes = slots[idx].plan?.frameBytes ?? 0
            slots[idx].dataSlab.withUnsafeBytes { raw in
                onReadyBytes(header, UnsafeRawBufferPointer(start: raw.baseAddress, count: frameBytes))
            }
        }
        bufferedBytes = max(0, bufferedBytes - slots[idx].storedBytes)
        slots[idx].deactivate()
        activeSlotCount = max(0, activeSlotCount - 1)
    }

    mutating func sortOrderScratch() {
        guard orderScratch.count > 1 else { return }
        var outer = 1
        while outer < orderScratch.count {
            let keyIdx = orderScratch[outer]
            let keyFrame = slots[keyIdx].frame
            var pos = outer - 1
            while pos >= 0, slots[orderScratch[pos]].frame > keyFrame {
                orderScratch[pos + 1] = orderScratch[pos]
                pos -= 1
            }
            orderScratch[pos + 1] = keyIdx
            outer += 1
        }
    }

    mutating func dropOlderThan(_ frame: UInt32) {
        if frame > 1 {
            droppedBelow = max(droppedBelow, frame - 1)
        }
        var slotIdx = 0
        while slotIdx < slots.count {
            if slots[slotIdx].active, slots[slotIdx].frame < frame {
                bufferedBytes = max(0, bufferedBytes - slots[slotIdx].storedBytes)
                slots[slotIdx].deactivate()
                activeSlotCount = max(0, activeSlotCount - 1)
            }
            slotIdx += 1
        }
        var idx = 0
        while idx < unseenDeadlines.count {
            if unseenDeadlines[idx].frame < frame {
                unseenDeadlines.remove(at: idx)
            } else {
                idx += 1
            }
        }
        pruneSubmittedFrames()
    }

    func isSubmitted(_ frame: UInt32) -> Bool {
        var idx = 0
        while idx < submittedList.count {
            if submittedList[idx] == frame {
                return true
            }
            idx += 1
        }
        return false
    }

    mutating func recordSubmitted(_ frame: UInt32) {
        if !isSubmitted(frame) {
            submittedList.append(frame)
        }
    }

    mutating func pruneSubmittedFrames() {
        let watermark = max(ackFrame, droppedBelow)
        guard watermark > Self.submittedRetentionWindow else { return }
        let floor = watermark - Self.submittedRetentionWindow
        var idx = 0
        while idx < submittedList.count {
            if submittedList[idx] < floor {
                submittedList.remove(at: idx)
            } else {
                idx += 1
            }
        }
    }

    mutating func recordTiming(for slab: FrameSlab) {
        let span = Self.elapsed(slab.completedAtUs, since: slab.firstArrivalUs)
        let timing = MediaReportTiming(
            frame: slab.frame,
            firstArrivalUs: UInt32(truncatingIfNeeded: slab.firstArrivalUs),
            spanUs: saturateU16(span),
            packets: saturateU16(slab.packetsReceived)
        )
        if recentTimings.count < MediaFlags.maxReportTimings {
            recentTimings.append(timing)
        }
        var shift = recentTimings.count - 1
        while shift > 0 {
            recentTimings[shift] = recentTimings[shift - 1]
            shift -= 1
        }
        recentTimings[0] = timing
    }

    mutating func appendLossSample(_ sample: LossSample) {
        if lossCount == Self.maxLossSamples {
            lossRing[lossHead] = sample
            lossHead = (lossHead + 1) % Self.maxLossSamples
        } else {
            let tail = (lossHead + lossCount) % Self.maxLossSamples
            lossRing[tail] = sample
            lossCount += 1
        }
    }

    mutating func pruneLossSamples(nowUs: UInt64) {
        let cutoff = nowUs >= Self.lossWindowUs ? (nowUs - Self.lossWindowUs) : 0
        while lossCount > 0, lossRing[lossHead].arrivalUs < cutoff {
            lossHead = (lossHead + 1) % Self.maxLossSamples
            lossCount -= 1
        }
    }

    static func clampedMaxFrameBytes(_ limit: Int) -> Int {
        guard limit > 0 else { return ShardPlan.maxFrameBytes }
        return min(limit, ShardPlan.maxFrameBytes)
    }

    static func elapsed(_ nowUs: UInt64, since startUs: UInt64) -> UInt64 {
        nowUs >= startUs ? (nowUs - startUs) : 0
    }
}
