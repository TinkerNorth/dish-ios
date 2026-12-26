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
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        self.arrivalUs = arrivalUs
        self.decodeUs = decodeUs
        self.width = width
        self.height = height
        self.failed = failed
    }
}

/// Fixed-capacity per-frame metadata ring shared lock-free between the single
/// submit thread (`ThreadRole.mediaReceive`) and VideoToolbox's static C output
/// callback (`ThreadRole.videoDecode`). Eliminates per-frame ObjC block /
/// Swift closure heap allocations in `VTDecompressionSessionDecodeFrame`.
private final class VideoDecodeCallbackContext: Sendable {
    private static let slotCount = 64
    private static let slotMask = slotCount - 1

    struct MetaSlot {
        var expectedGeneration: UInt64 = 0
        var frame: UInt32 = 0
        var isKeyframe = false
        var sendTimeUs: UInt32 = 0
        var captureAgeUs: UInt32 = 0
        var arrivalUs: UInt64 = 0
        var submitUs: UInt64 = 0
    }

    let mailbox: PictureFrameMailbox
    let onDecoded: @Sendable (DecodedVideoEvent) -> Void
    private let generation = Atomic<UInt64>(0)
    private let nextSlot = Atomic<Int>(0)
    private let slotsAddress: Int

    init(mailbox: PictureFrameMailbox, onDecoded: @escaping @Sendable (DecodedVideoEvent) -> Void) {
        self.mailbox = mailbox
        self.onDecoded = onDecoded
        let ptr = UnsafeMutablePointer<MetaSlot>.allocate(capacity: Self.slotCount)
        ptr.initialize(repeating: MetaSlot(), count: Self.slotCount)
        slotsAddress = Int(bitPattern: ptr)
    }

    deinit {
        if let ptr = UnsafeMutablePointer<MetaSlot>(bitPattern: slotsAddress) {
            ptr.deinitialize(count: Self.slotCount)
            ptr.deallocate()
        }
    }

    func advanceGeneration() {
        generation.wrappingAdd(1, ordering: .acquiringAndReleasing)
    }

    func storeMeta(
        frame: UInt32,
        isKeyframe: Bool,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        arrivalUs: UInt64,
        submitUs: UInt64
    ) -> UnsafeMutableRawPointer? {
        guard let base = UnsafeMutablePointer<MetaSlot>(bitPattern: slotsAddress) else { return nil }
        let idx = nextSlot.wrappingAdd(1, ordering: .relaxed).oldValue & Self.slotMask
        let gen = generation.load(ordering: .acquiring)
        base[idx] = MetaSlot(
            expectedGeneration: gen,
            frame: frame,
            isKeyframe: isKeyframe,
            sendTimeUs: sendTimeUs,
            captureAgeUs: captureAgeUs,
            arrivalUs: arrivalUs,
            submitUs: submitUs
        )
        return UnsafeMutableRawPointer(bitPattern: idx + 1)
    }

    func handleOutput(
        sourceFrameRefCon: UnsafeMutableRawPointer?,
        status: OSStatus,
        imageBuffer: CVImageBuffer?
    ) {
        #if LOCK_STATS
        ThreadRole.videoDecode.enterThread()
        #endif
        guard let sourceFrameRefCon,
              let base = UnsafeMutablePointer<MetaSlot>(bitPattern: slotsAddress) else { return }
        let encoded = Int(bitPattern: sourceFrameRefCon)
        guard encoded >= 1, encoded <= Self.slotCount else { return }
        let meta = base[encoded - 1]
        guard generation.load(ordering: .acquiring) == meta.expectedGeneration else { return }

        let doneUs = monotonicMicrosNow()
        let decodeUs = doneUs > meta.submitUs ? (doneUs - meta.submitUs) : 0
        guard status == noErr, let pixelBuffer = imageBuffer else {
            onDecoded(DecodedVideoEvent(
                frame: meta.frame,
                isKeyframe: meta.isKeyframe,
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
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        mailbox.post(pixelBuffer)
        onDecoded(DecodedVideoEvent(
            frame: meta.frame,
            isKeyframe: meta.isKeyframe,
            sendTimeUs: meta.sendTimeUs,
            captureAgeUs: meta.captureAgeUs,
            arrivalUs: meta.arrivalUs,
            decodeUs: decodeUs,
            width: width,
            height: height,
            failed: false
        ))
    }
}

/// Static C-convention VideoToolbox output callback invoked on VT's decode
/// thread with zero per-frame closure/block allocations.
private let videoToolboxStaticOutputCallback: VTDecompressionOutputCallback = { refCon, sourceRefCon, status, _, imageBuffer, _, _ in
    guard let refCon else { return }
    let ctx = Unmanaged<VideoDecodeCallbackContext>.fromOpaque(refCon).takeUnretainedValue()
    autoreleasepool {
        ctx.handleOutput(sourceFrameRefCon: sourceRefCon, status: status, imageBuffer: imageBuffer)
    }
}

/// Hardware-accelerated (with automatic software fallback on Simulator)
/// VideoToolbox H.264 / HEVC decoder producing zero-copy Metal-compatible NV12
/// `CVPixelBuffer`s directly into `PictureFrameMailbox`.
///
/// Single-threaded ownership: `submit`, `reset`, and `invalidate` run on the
/// media receive thread; only `videoToolboxStaticOutputCallback` runs on VT's
/// decode thread, posting to lock-free `PictureFrameMailbox` and `onDecoded`.
package final class VideoToolboxDecoder {

    private let codec: ScreenVideoCodec
    private let callbackContext: VideoDecodeCallbackContext
    private let onFatalError: @Sendable () -> Void

    private var formatDescription: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var lastVPS: [Data] = []
    private var lastSPS: [Data] = []
    private var lastPPS: [Data] = []
    private var awaitingKeyframe = true
    private var fatalNotified = false

    package init(
        codec: ScreenVideoCodec,
        mailbox: PictureFrameMailbox,
        onDecoded: @escaping @Sendable (DecodedVideoEvent) -> Void,
        onFatalError: @escaping @Sendable () -> Void
    ) {
        self.codec = codec
        callbackContext = VideoDecodeCallbackContext(mailbox: mailbox, onDecoded: onDecoded)
        self.onFatalError = onFatalError
    }

    deinit {
        invalidate()
    }

    /// Tears down the decompression session, draining in-flight callbacks, and
    /// waits for a fresh keyframe (used for Rule 7 2 s stall or decode error).
    package func reset() {
        teardownSession()
        formatDescription = nil
        lastVPS = []
        lastSPS = []
        lastPPS = []
        awaitingKeyframe = true
    }

    /// Drains all in-flight async callbacks and releases the session permanently.
    package func invalidate() {
        teardownSession()
        formatDescription = nil
    }

    /// Submits one complete Annex B frame for asynchronous decode.
    @discardableResult
    package func submit(
        frame: UInt32,
        annexB: Data,
        isKeyframe: Bool,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        arrivalUs: UInt64,
        submitUs: UInt64
    ) -> Bool {
        let scanned = AnnexBParser.inspect(annexB, codec: codec)
        let keyframe = isKeyframe || scanned.isKeyframe
        if !updateFormatIfNeeded(scanned: scanned) {
            return false
        }
        guard scanned.sampleByteCount > 0, let formatDescription else { return false }
        if awaitingKeyframe, !keyframe {
            return false
        }
        if session == nil, !createSession(formatDescription: formatDescription) {
            notifyFatalOnce()
            return false
        }
        guard let session,
              let sampleBuffer = makeSampleBuffer(from: annexB, scanned: scanned, format: formatDescription, frame: frame),
              let frameRef = callbackContext.storeMeta(
                  frame: frame,
                  isKeyframe: keyframe,
                  sendTimeUs: sendTimeUs,
                  captureAgeUs: captureAgeUs,
                  arrivalUs: arrivalUs,
                  submitUs: submitUs
              ) else
        {
            return false
        }
        var infoFlags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            frameRefcon: frameRef,
            infoFlagsOut: &infoFlags
        )
        if status == kVTInvalidSessionErr {
            reset()
        }
        let accepted = status == noErr
        if accepted {
            awaitingKeyframe = false
        }
        return accepted
    }

    // MARK: - Format & Session

    private func teardownSession() {
        callbackContext.advanceGeneration()
        guard let existing = session else { return }
        session = nil
        VTDecompressionSessionWaitForAsynchronousFrames(existing)
        VTDecompressionSessionInvalidate(existing)
    }

    private func updateFormatIfNeeded(scanned: ScannedAnnexBFrame) -> Bool {
        let vps = scanned.vps.isEmpty ? lastVPS : scanned.vps
        let sps = scanned.sps.isEmpty ? lastSPS : scanned.sps
        let pps = scanned.pps.isEmpty ? lastPPS : scanned.pps
        let hasRequiredSets = codec == .hevc ? (!vps.isEmpty && !sps.isEmpty && !pps.isEmpty) : (!sps.isEmpty && !pps.isEmpty)
        guard hasRequiredSets else { return formatDescription != nil }

        let changed = vps != lastVPS || sps != lastSPS || pps != lastPPS || formatDescription == nil
        guard changed else { return true }

        guard let nextFormat = buildFormatDescription(vps: vps, sps: sps, pps: pps) else {
            notifyFatalOnce()
            return false
        }
        lastVPS = vps
        lastSPS = sps
        lastPPS = pps
        formatDescription = nextFormat

        if let existing = session, !VTDecompressionSessionCanAcceptFormatDescription(existing, formatDescription: nextFormat) {
            teardownSession()
        }
        return true
    }

    private func buildFormatDescription(vps: [Data], sps: [Data], pps: [Data]) -> CMVideoFormatDescription? {
        let sets: [Data] = codec == .hevc ? (vps + sps + pps) : (sps + pps)
        let sizes = sets.map(\.count)
        var format: CMVideoFormatDescription?
        let status: OSStatus = withParameterSetPointers(sets) { pointers in
            if codec == .hevc {
                return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: pointers.count,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    extensions: nil,
                    formatDescriptionOut: &format
                )
            }
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: pointers.count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: 4,
                formatDescriptionOut: &format
            )
        }
        return status == noErr ? format : nil
    }

    private func createSession(formatDescription: CMVideoFormatDescription) -> Bool {
        let pixelAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        let decoderSpec: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true
        ]
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: videoToolboxStaticOutputCallback,
            decompressionOutputRefCon: Unmanaged.passUnretained(callbackContext).toOpaque()
        )
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: pixelAttributes as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &created
        )
        guard status == noErr, let created else { return false }
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = created
        return true
    }

    private func makeSampleBuffer(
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

    private func makeBlockBuffer(from annexB: Data, scanned: ScannedAnnexBFrame) -> CMBlockBuffer? {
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

    private func notifyFatalOnce() {
        guard !fatalNotified else { return }
        fatalNotified = true
        onFatalError()
    }
}

/// Recursive helper giving `CMVideoFormatDescriptionCreateFrom*ParameterSets`
/// valid `UnsafePointer<UInt8>` pointers spanning every `Data` buffer.
private func withParameterSetPointers<R>(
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
