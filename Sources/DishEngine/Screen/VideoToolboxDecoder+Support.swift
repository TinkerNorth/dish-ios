// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import VideoToolbox

/// Completion reported asynchronously by `VideoToolboxDecoder` when a submitted
/// access unit finishes decoding (or fails).
package struct DecodedVideoEvent: Sendable {
    package let frame: UInt32
    package let isKeyframe: Bool
    package let isHdr10: Bool
    package let captureUs: UInt32
    package let encodeUs: UInt32
    package let sendTimeUs: UInt32
    package let captureAgeUs: UInt32
    package let arrivalUs: UInt64
    package let decodeUs: UInt64
    package let width: Int
    package let height: Int
    package let failed: Bool

    package init(
        frame: UInt32,
        isKeyframe: Bool,
        isHdr10: Bool = false,
        captureUs: UInt32 = 0,
        encodeUs: UInt32 = 0,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        arrivalUs: UInt64,
        decodeUs: UInt64,
        width: Int,
        height: Int,
        failed: Bool
    ) {
        self.frame = frame
        self.isKeyframe = isKeyframe
        self.isHdr10 = isHdr10
        self.captureUs = captureUs
        self.encodeUs = encodeUs
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        self.arrivalUs = arrivalUs
        self.decodeUs = decodeUs
        self.width = width
        self.height = height
        self.failed = failed
    }
}

/// Atomic generation token gating asynchronous VideoToolbox callbacks so stale
/// completions from a reset, replaced, or invalidated session are discarded.
final class DecoderGeneration: Sendable {
    private let counter = Atomic<UInt64>(0)

    var current: UInt64 {
        counter.load(ordering: .acquiring)
    }

    func advance() {
        counter.wrappingAdd(1, ordering: .acquiringAndReleasing)
    }
}

/// Per-frame metadata slot held in a fixed 64-entry ring so VideoToolbox's C
/// output callback receives zero-allocation frame context without ObjC block copies.
struct DecodeMeta: Sendable {
    var expectedGeneration: UInt64 = 0
    var frame: UInt32 = 0
    var isKeyframe = false
    var isHdr10 = false
    var captureUs: UInt32 = 0
    var encodeUs: UInt32 = 0
    var sendTimeUs: UInt32 = 0
    var captureAgeUs: UInt32 = 0
    var arrivalUs: UInt64 = 0
    var submitUs: UInt64 = 0
}

/// Immutable callback context owned by `VideoToolboxDecoder` for the full
/// lifetime of its decompression session (`teardownSession` drains all async
/// frames via `VTDecompressionSessionWaitForAsynchronousFrames` before `deinit`).
final class DecodeCallbackContext: Sendable {
    static let slotCapacity = 64
    static let slotMask = 63

    let generation = DecoderGeneration()
    let mailbox: PictureFrameMailbox
    let onDecoded: @Sendable (DecodedVideoEvent) -> Void
    let metaSlotsAddress: Int

    init(mailbox: PictureFrameMailbox, onDecoded: @escaping @Sendable (DecodedVideoEvent) -> Void) {
        self.mailbox = mailbox
        self.onDecoded = onDecoded
        let ptr = UnsafeMutablePointer<DecodeMeta>.allocate(capacity: Self.slotCapacity)
        ptr.initialize(repeating: DecodeMeta(), count: Self.slotCapacity)
        metaSlotsAddress = Int(bitPattern: ptr)
    }

    deinit {
        if let ptr = UnsafeMutablePointer<DecodeMeta>(bitPattern: metaSlotsAddress) {
            ptr.deinitialize(count: Self.slotCapacity)
            ptr.deallocate()
        }
    }

    func storeMeta(_ meta: DecodeMeta, at slot: Int) {
        guard let ptr = UnsafeMutablePointer<DecodeMeta>(bitPattern: metaSlotsAddress) else { return }
        ptr[slot & Self.slotMask] = meta
    }

    func loadMeta(at slot: Int) -> DecodeMeta? {
        guard let ptr = UnsafeMutablePointer<DecodeMeta>(bitPattern: metaSlotsAddress) else { return nil }
        return ptr[slot & Self.slotMask]
    }
}

/// Static C callback registered on `VTDecompressionSession` so decoded frames
/// deliver with zero per-frame closure allocation and strict `autoreleasepool` scoping.
func videoToolboxOutputCallback(
    decompressionOutputRefCon: UnsafeMutableRawPointer?,
    sourceFrameRefCon: UnsafeMutableRawPointer?,
    status: OSStatus,
    infoFlags _: VTDecodeInfoFlags,
    imageBuffer: CVImageBuffer?,
    presentationTimeStamp _: CMTime,
    presentationDuration _: CMTime
) {
    autoreleasepool {
        guard let decompressionOutputRefCon, let sourceFrameRefCon else { return }
        let context = Unmanaged<DecodeCallbackContext>.fromOpaque(decompressionOutputRefCon).takeUnretainedValue()
        let slot = Int(bitPattern: sourceFrameRefCon) - 1
        guard slot >= 0, slot < DecodeCallbackContext.slotCapacity,
              let meta = context.loadMeta(at: slot),
              context.generation.current == meta.expectedGeneration else { return }
        deliverDecodedVideoFrame(
            decodeStatus: status,
            imageBuffer: imageBuffer,
            meta: meta,
            mailbox: context.mailbox,
            onDecoded: context.onDecoded
        )
    }
}

private func deliverDecodedVideoFrame(
    decodeStatus: OSStatus,
    imageBuffer: CVImageBuffer?,
    meta: DecodeMeta,
    mailbox: PictureFrameMailbox,
    onDecoded: @Sendable (DecodedVideoEvent) -> Void
) {
    let doneUs = monotonicMicrosNow()
    let decodeUs = doneUs > meta.submitUs ? (doneUs - meta.submitUs) : 0
    guard decodeStatus == noErr, let pixelBuffer = imageBuffer else {
        onDecoded(DecodedVideoEvent(
            frame: meta.frame,
            isKeyframe: meta.isKeyframe,
            isHdr10: meta.isHdr10,
            captureUs: meta.captureUs,
            encodeUs: meta.encodeUs,
            sendTimeUs: meta.sendTimeUs,
            captureAgeUs: meta.captureAgeUs,
            arrivalUs: meta.arrivalUs,
            decodeUs: decodeUs,
            width: 0,
            height: 0,
            failed: true
        ))
        return
    }
    let tenBit = CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    let isHdr10 = meta.isHdr10 || tenBit
    if isHdr10 {
        tagHdr10AttachmentsIfAbsent(on: pixelBuffer)
    }
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    mailbox.post(pixelBuffer, isHdr10: isHdr10)
    onDecoded(DecodedVideoEvent(
        frame: meta.frame,
        isKeyframe: meta.isKeyframe,
        isHdr10: isHdr10,
        captureUs: meta.captureUs,
        encodeUs: meta.encodeUs,
        sendTimeUs: meta.sendTimeUs,
        captureAgeUs: meta.captureAgeUs,
        arrivalUs: meta.arrivalUs,
        decodeUs: decodeUs,
        width: width,
        height: height,
        failed: false
    ))
}

private func tagHdr10AttachmentsIfAbsent(on pixelBuffer: CVPixelBuffer) {
    if CVBufferCopyAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, nil) == nil {
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_2020,
            .shouldPropagate
        )
    }
    if CVBufferCopyAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, nil) == nil {
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,
            .shouldPropagate
        )
    }
    if CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil) == nil {
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferYCbCrMatrixKey,
            kCVImageBufferYCbCrMatrix_ITU_R_2020,
            .shouldPropagate
        )
    }
}

/// Recursive helper giving `CMVideoFormatDescriptionCreateFrom*ParameterSets`
/// valid `UnsafePointer<UInt8>` pointers spanning every `Data` buffer.
func withParameterSetPointers<R>(
    _ sets: [Data],
    accumulated: [UnsafePointer<UInt8>] = [],
    body: ([UnsafePointer<UInt8>]) -> R
) -> R {
    let index = accumulated.count
    guard index < sets.count else {
        return body(accumulated)
    }
    return sets[index].withUnsafeBytes { raw in
        guard let typed = raw.bindMemory(to: UInt8.self).baseAddress else {
            return body(accumulated)
        }
        return withParameterSetPointers(sets, accumulated: accumulated + [typed], body: body)
    }
}

/// Monotonic uptime clock in microseconds matching `CLOCK_UPTIME_RAW`.
package func monotonicMicrosNow() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000
}

extension VideoToolboxDecoder {

    static func makeSampleBuffer(
        from annexB: Data,
        scanned: ScannedAnnexBFrame,
        format: CMVideoFormatDescription,
        frame: UInt32
    ) -> CMSampleBuffer? {
        guard let blockBuffer = makeBlockBuffer(from: annexB, scanned: scanned) else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime.invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: 90000),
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

    private static func makeBlockBuffer(from annexB: Data, scanned: ScannedAnnexBFrame) -> CMBlockBuffer? {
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
        AnnexBParser.writeLengthPrefixedSlices(
            from: annexB,
            ranges: scanned.sliceRanges,
            into: UnsafeMutableRawPointer(dataPointer)
        )
        return blockBuffer
    }
}
