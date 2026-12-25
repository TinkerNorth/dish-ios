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

/// Atomic generation token gating asynchronous VideoToolbox callbacks so stale
/// completions from a reset, replaced, or invalidated session are discarded.
private final class DecoderGeneration: Sendable {
    private let counter = Atomic<UInt64>(0)

    var current: UInt64 {
        counter.load(ordering: .acquiring)
    }

    func advance() {
        counter.wrappingAdd(1, ordering: .acquiringAndReleasing)
    }
}

/// Hardware-accelerated (with automatic software fallback on Simulator)
/// VideoToolbox H.264 / HEVC decoder producing zero-copy Metal-compatible NV12
/// `CVPixelBuffer`s directly into `PictureFrameMailbox`.
///
/// Single-threaded ownership: `submit`, `reset`, and `invalidate` run on the
/// media receive thread; only the async VT output closure runs on VT's decode
/// thread, posting to lock-free `PictureFrameMailbox` and `onDecoded`.
/// Every teardown advances `generation` and drains in-flight async frames via
/// `VTDecompressionSessionWaitForAsynchronousFrames` before invalidating so
/// `DecodeCompletionRing` stays strictly SPSC and no late callback can post
/// after `reset()` or `invalidate()`.
package final class VideoToolboxDecoder {

    private let codec: ScreenVideoCodec
    private let mailbox: PictureFrameMailbox
    private let onDecoded: @Sendable (DecodedVideoEvent) -> Void
    private let onFatalError: @Sendable () -> Void
    private let generation = DecoderGeneration()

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
        self.mailbox = mailbox
        self.onDecoded = onDecoded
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
    /// Returns `true` if the frame was accepted into VideoToolbox (and will
    /// eventually invoke `onDecoded`), or `false` if skipped/failed before submit.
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
              let sampleBuffer = makeSampleBuffer(from: annexB, scanned: scanned, format: formatDescription, frame: frame) else
        {
            return false
        }
        let meta = DecodeMeta(
            frame: frame,
            isKeyframe: keyframe,
            sendTimeUs: sendTimeUs,
            captureAgeUs: captureAgeUs,
            arrivalUs: arrivalUs,
            submitUs: submitUs
        )
        let accepted = decode(sampleBuffer: sampleBuffer, on: session, meta: meta)
        if accepted {
            awaitingKeyframe = false
        }
        return accepted
    }

    // MARK: - Format & Session

    private func teardownSession() {
        generation.advance()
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
        // Prefer hardware decode; VideoToolbox automatically falls back to
        // software decode on iOS Simulator or unsupported hardware.
        let decoderSpec: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true
        ]
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: pixelAttributes as CFDictionary,
            outputCallback: nil,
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

    private struct DecodeMeta: Sendable {
        let frame: UInt32
        let isKeyframe: Bool
        let sendTimeUs: UInt32
        let captureAgeUs: UInt32
        let arrivalUs: UInt64
        let submitUs: UInt64
    }

    private func decode(
        sampleBuffer: CMSampleBuffer,
        on session: VTDecompressionSession,
        meta: DecodeMeta
    ) -> Bool {
        let mailbox = mailbox
        let onDecoded = onDecoded
        let generation = generation
        let expectedGeneration = generation.current
        var infoFlags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: &infoFlags
        ) { decodeStatus, _, imageBuffer, _, _ in
            guard generation.current == expectedGeneration else { return }
            Self.deliverDecodedFrame(
                decodeStatus: decodeStatus,
                imageBuffer: imageBuffer,
                meta: meta,
                mailbox: mailbox,
                onDecoded: onDecoded
            )
        }
        if status == kVTInvalidSessionErr {
            reset()
        }
        return status == noErr
    }

    private static func deliverDecodedFrame(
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
