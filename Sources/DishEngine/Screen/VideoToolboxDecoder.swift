// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import Foundation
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

/// Hardware-accelerated (with automatic software fallback on Simulator)
/// VideoToolbox H.264 / HEVC decoder producing zero-copy Metal-compatible NV12
/// `CVPixelBuffer`s directly into `PictureFrameMailbox`.
///
/// Single-threaded ownership: `submit`, `reset`, and `invalidate` run on the
/// media receive thread; only the async VT output closure runs on VT's decode
/// thread, posting to lock-free `PictureFrameMailbox` and `onDecoded`.
package final class VideoToolboxDecoder {

    private let codec: ScreenVideoCodec
    private let mailbox: PictureFrameMailbox
    private let onDecoded: @Sendable (DecodedVideoEvent) -> Void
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
        self.mailbox = mailbox
        self.onDecoded = onDecoded
        self.onFatalError = onFatalError
    }

    deinit {
        invalidate()
    }

    /// Tears down the decompression session and waits for a fresh keyframe
    /// (used for Rule 7 2 s decoder stall recovery).
    package func reset() {
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        formatDescription = nil
        lastVPS = []
        lastSPS = []
        lastPPS = []
        awaitingKeyframe = true
    }

    /// Releases the decompression session permanently on stream close.
    package func invalidate() {
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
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
        let parsed = AnnexBParser.parse(annexB, codec: codec)
        let keyframe = isKeyframe || parsed.isKeyframe
        if !updateFormatIfNeeded(parsed: parsed) {
            return false
        }
        if awaitingKeyframe {
            guard keyframe else { return false }
            awaitingKeyframe = false
        }
        guard !parsed.sampleData.isEmpty, let formatDescription else { return false }
        if session == nil, !createSession(formatDescription: formatDescription) {
            notifyFatalOnce()
            return false
        }
        guard let session, let sampleBuffer = makeSampleBuffer(parsed.sampleData, format: formatDescription, frame: frame) else {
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
        return decode(sampleBuffer: sampleBuffer, on: session, meta: meta)
    }

    // MARK: - Format & Session

    private func updateFormatIfNeeded(parsed: ParsedAnnexBFrame) -> Bool {
        let vps = parsed.vps.isEmpty ? lastVPS : parsed.vps
        let sps = parsed.sps.isEmpty ? lastSPS : parsed.sps
        let pps = parsed.pps.isEmpty ? lastPPS : parsed.pps
        let hasRequiredSets = codec == .h265 ? (!vps.isEmpty && !sps.isEmpty && !pps.isEmpty) : (!sps.isEmpty && !pps.isEmpty)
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
            VTDecompressionSessionInvalidate(existing)
            session = nil
        }
        return true
    }

    private func buildFormatDescription(vps: [Data], sps: [Data], pps: [Data]) -> CMVideoFormatDescription? {
        let sets: [Data] = codec == .h265 ? (vps + sps + pps) : (sps + pps)
        let sizes = sets.map(\.count)
        var format: CMVideoFormatDescription?
        let status: OSStatus = withParameterSetPointers(sets) { pointers in
            if codec == .h265 {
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
        _ sampleData: Data,
        format: CMVideoFormatDescription,
        frame: UInt32
    ) -> CMSampleBuffer? {
        var blockBuffer: CMBlockBuffer?
        let length = sampleData.count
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
        guard status == kCMBlockBufferNoErr, let blockBuffer else { return nil }
        status = sampleData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: length
            )
        }
        guard status == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime.invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: 90000),
            decodeTimeStamp: CMTime.invalid
        )
        var sampleSize = length
        var sampleBuffer: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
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
        var infoFlags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: &infoFlags
        ) { decodeStatus, _, imageBuffer, _, _ in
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
        if status == kVTInvalidSessionErr {
            reset()
        }
        return status == noErr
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
