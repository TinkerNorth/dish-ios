// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import DishCore
import Foundation

extension VideoToolboxDecoder {

    package static func presentationTime(submitUs: UInt64) -> CMTime {
        CMTime(value: CMTimeValue(submitUs), timescale: 1_000_000)
    }

    func makeSampleBuffer(
        from annexB: UnsafeRawBufferPointer,
        scanned: ScannedAnnexBFrame,
        format: CMVideoFormatDescription,
        submitUs: UInt64
    ) -> CMSampleBuffer? {
        guard let blockBuffer = makeBlockBuffer(from: annexB, scanned: scanned) else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime.invalid,
            presentationTimeStamp: Self.presentationTime(submitUs: submitUs),
            decodeTimeStamp: CMTime.invalid
        )
        var sampleSize = scanned.sampleByteCount
        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        return status == noErr ? sampleBuffer : nil
    }

    private func makeBlockBuffer(from annexB: UnsafeRawBufferPointer, scanned: ScannedAnnexBFrame) -> CMBlockBuffer? {
        var blockBuffer: CMBlockBuffer?
        let length = scanned.sampleByteCount
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == kCMBlockBufferNoErr, let blockBuffer, CMBlockBufferAssureBlockMemory(blockBuffer) == kCMBlockBufferNoErr else {
            return nil
        }
        var dataPointer: UnsafeMutablePointer<Int8>?
        var totalLength = 0
        status = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        )
        guard status == kCMBlockBufferNoErr, let dataPointer, totalLength >= length else { return nil }
        if codec == .av1 {
            if let srcBase = annexB.baseAddress {
                UnsafeMutableRawPointer(dataPointer).copyMemory(from: srcBase, byteCount: length)
            }
        } else {
            AnnexBParser.writeLengthPrefixedSlices(
                from: annexB,
                ranges: scanned.sliceRanges,
                into: UnsafeMutableRawPointer(dataPointer)
            )
        }
        return blockBuffer
    }
}

/// Monotonic uptime clock in microseconds matching `CLOCK_UPTIME_RAW`.
package func monotonicMicrosNow() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000
}
