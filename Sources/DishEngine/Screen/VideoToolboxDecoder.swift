// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Hardware-accelerated (with automatic software fallback on Simulator)
/// VideoToolbox H.264 / HEVC / AV1 (8-bit SDR NV12, 10-bit HDR10 P010, and
/// YUV 4:4:4) decoder producing zero-copy Metal-compatible `CVPixelBuffer`s
/// directly into `PictureFrameMailbox` via a zero-allocation C output callback.
///
/// Single-threaded ownership: `submit`, `reset`, and `invalidate` run on the
/// media receive thread; only `videoToolboxStaticOutputCallback` runs on VT's
/// decode thread (`ThreadRole.videoDecode`), posting to lock-free
/// `PictureFrameMailbox` and `onDecoded`.
package final class VideoToolboxDecoder {

    private let codec: ScreenVideoCodec
    private let streamHdr10: Bool
    private let streamChroma444: Bool
    private let callbackContext: VideoDecodeCallbackContext
    private let onFormatChanged: (@Sendable (CMVideoFormatDescription) -> Void)?
    private let onFatalError: @Sendable () -> Void

    private var formatDescription: CMVideoFormatDescription?
    private var formatIndicatesHdr10 = false
    private var session: VTDecompressionSession?
    private var sessionIsHdr10 = false
    private var sessionIsChroma444 = false
    private var lastVPS: [Data] = []
    private var lastSPS: [Data] = []
    private var lastPPS: [Data] = []
    private var lastAv1SeqHeader: Data?
    private var scannedScratch = ScannedAnnexBFrame()
    private var awaitingKeyframe = true
    private var fatalNotified = false

    package init(
        codec: ScreenVideoCodec,
        streamHdr10: Bool = false,
        streamChroma444: Bool = false,
        mailbox: PictureFrameMailbox,
        onFormatChanged: (@Sendable (CMVideoFormatDescription) -> Void)? = nil,
        onDecoded: @escaping @Sendable (DecodedVideoEvent) -> Void,
        onFatalError: @escaping @Sendable () -> Void
    ) {
        self.codec = codec
        self.streamHdr10 = streamHdr10
        self.streamChroma444 = streamChroma444
        callbackContext = VideoDecodeCallbackContext(mailbox: mailbox, onDecoded: onDecoded)
        self.onFormatChanged = onFormatChanged
        self.onFatalError = onFatalError
        scannedScratch.sliceRanges.reserveCapacity(16)
    }

    deinit {
        invalidate()
    }

    /// Tears down the decompression session, draining in-flight callbacks, and
    /// waits for a fresh keyframe (used for Rule 7 2 s stall or decode error).
    package func reset() {
        teardownSession()
        formatDescription = nil
        formatIndicatesHdr10 = false
        lastVPS = []
        lastSPS = []
        lastPPS = []
        lastAv1SeqHeader = nil
        awaitingKeyframe = true
    }

    /// Drains all in-flight async callbacks and releases the session permanently.
    package func invalidate() {
        teardownSession()
        formatDescription = nil
        formatIndicatesHdr10 = false
    }

    /// Submits one complete Annex B / AV1 OBU frame from a `Data` buffer for async decode.
    @discardableResult
    package func submit(
        frame: UInt32,
        annexB: Data,
        isKeyframe: Bool,
        isHdr10: Bool = false,
        isChroma444: Bool = false,
        captureUs: UInt32 = 0,
        encodeUs: UInt32 = 0,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        arrivalUs: UInt64,
        submitUs: UInt64
    ) -> Bool {
        annexB.withUnsafeBytes { raw in
            submit(
                frame: frame,
                annexB: raw,
                isKeyframe: isKeyframe,
                isHdr10: isHdr10,
                isChroma444: isChroma444,
                captureUs: captureUs,
                encodeUs: encodeUs,
                sendTimeUs: sendTimeUs,
                captureAgeUs: captureAgeUs,
                arrivalUs: arrivalUs,
                submitUs: submitUs
            )
        }
    }

    /// Zero-copy submit directly from a `FrameSlab` byte view, reusing
    /// `scannedScratch` and cached `formatIndicatesHdr10` so steady-state
    /// frames incur zero intermediate `Data` copies and zero per-frame CF bridging.
    @discardableResult
    package func submit(
        frame: UInt32,
        annexB: UnsafeRawBufferPointer,
        isKeyframe: Bool,
        isHdr10: Bool = false,
        isChroma444: Bool = false,
        captureUs: UInt32 = 0,
        encodeUs: UInt32 = 0,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        arrivalUs: UInt64,
        submitUs: UInt64
    ) -> Bool {
        AnnexBParser.inspect(annexB, codec: codec, into: &scannedScratch)
        let keyframe = isKeyframe || scannedScratch.isKeyframe
        guard updateFormatIfNeeded(scanned: scannedScratch),
              scannedScratch.sampleByteCount > 0,
              let formatDescription,
              !awaitingKeyframe || keyframe else { return false }
        let wantsHdr10 = isHdr10 || streamHdr10 || formatIndicatesHdr10
        let wants444 = isChroma444 || streamChroma444
        guard ensureSession(formatDescription: formatDescription, isHdr10: wantsHdr10, isChroma444: wants444),
              let session,
              let sampleBuffer = makeSampleBuffer(from: annexB, scanned: scannedScratch, format: formatDescription, frame: frame),
              let frameRef = callbackContext.storeMeta(
                  frame: frame,
                  isKeyframe: keyframe,
                  isHdr10: wantsHdr10,
                  captureUs: captureUs,
                  encodeUs: encodeUs,
                  sendTimeUs: sendTimeUs,
                  captureAgeUs: captureAgeUs,
                  arrivalUs: arrivalUs,
                  submitUs: submitUs
              ) else { return false }
        return dispatchDecode(sampleBuffer: sampleBuffer, on: session, frameRef: frameRef)
    }

    // MARK: - Format & Session

    private func ensureSession(formatDescription: CMVideoFormatDescription, isHdr10: Bool, isChroma444: Bool) -> Bool {
        if session != nil, isHdr10 != sessionIsHdr10 || isChroma444 != sessionIsChroma444 {
            teardownSession()
        }
        if session == nil, !createSession(formatDescription: formatDescription, isHdr10: isHdr10, isChroma444: isChroma444) {
            notifyFatalOnce()
            return false
        }
        return true
    }

    private func dispatchDecode(
        sampleBuffer: CMSampleBuffer,
        on session: VTDecompressionSession,
        frameRef: UnsafeMutableRawPointer
    ) -> Bool {
        var infoFlags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression, ._1xRealTimePlayback],
            frameRefcon: frameRef,
            infoFlagsOut: &infoFlags
        )
        if status != noErr {
            callbackContext.releaseMeta(frameRef)
        }
        if status == kVTInvalidSessionErr {
            reset()
        }
        let accepted = status == noErr
        if accepted {
            awaitingKeyframe = false
        }
        return accepted
    }

    private func teardownSession() {
        callbackContext.advanceGeneration()
        if let existing = session {
            session = nil
            sessionIsHdr10 = false
            sessionIsChroma444 = false
            VTDecompressionSessionWaitForAsynchronousFrames(existing)
            VTDecompressionSessionInvalidate(existing)
        }
        callbackContext.clearInFlightAfterDrain()
    }

    private func updateFormatIfNeeded(scanned: ScannedAnnexBFrame) -> Bool {
        if codec == .av1 {
            return updateAv1FormatIfNeeded(scanned: scanned)
        }
        let vps = scanned.vps.isEmpty ? lastVPS : scanned.vps
        let rawSps = scanned.sps.isEmpty ? lastSPS : scanned.sps
        let pps = scanned.pps.isEmpty ? lastPPS : scanned.pps
        let hasRequiredSets = codec == .hevc ? (!vps.isEmpty && !rawSps.isEmpty && !pps.isEmpty) : (!rawSps.isEmpty && !pps.isEmpty)
        guard hasRequiredSets else { return formatDescription != nil }

        let sps = codec == .hevc ? rawSps.map(AnnexBParser.ensureHevcSpsZeroReorder) : rawSps
        let changed = vps != lastVPS || sps != lastSPS || pps != lastPPS || formatDescription == nil
        guard changed else { return true }

        guard let nextFormat = buildFormatDescription(vps: vps, sps: sps, pps: pps) else {
            notifyFatalOnce()
            return false
        }
        lastVPS = vps
        lastSPS = sps
        lastPPS = pps
        adoptFormatDescription(nextFormat)
        return true
    }

    private func updateAv1FormatIfNeeded(scanned: ScannedAnnexBFrame) -> Bool {
        guard let seqHeader = scanned.av1SequenceHeader ?? lastAv1SeqHeader else {
            return formatDescription != nil
        }
        guard seqHeader != lastAv1SeqHeader || formatDescription == nil else { return true }
        guard let info = AnnexBParser.parseAv1SequenceHeader(seqHeader) else {
            notifyFatalOnce()
            return false
        }
        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [
                "av1C": info.av1CRecord as CFData
            ]
        ]
        var created: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_AV1,
            width: info.width,
            height: info.height,
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &created
        )
        guard status == noErr, let created else {
            notifyFatalOnce()
            return false
        }
        lastAv1SeqHeader = seqHeader
        adoptFormatDescription(created, forceHdr10: info.isHdr10)
        return true
    }

    private func adoptFormatDescription(_ nextFormat: CMVideoFormatDescription, forceHdr10: Bool = false) {
        formatDescription = nextFormat
        formatIndicatesHdr10 = forceHdr10 || Self.formatDescriptionIndicatesHdr10(nextFormat)
        onFormatChanged?(nextFormat)
        if let existing = session, !VTDecompressionSessionCanAcceptFormatDescription(existing, formatDescription: nextFormat) {
            teardownSession()
        }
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

    private func createSession(formatDescription: CMVideoFormatDescription, isHdr10: Bool, isChroma444: Bool) -> Bool {
        let pixelFormat = Self.preferredPixelFormat(isHdr10: isHdr10, isChroma444: isChroma444)
        let pixelAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: Int(pixelFormat),
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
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
        sessionIsHdr10 = isHdr10
        sessionIsChroma444 = isChroma444
        return true
    }

    private func notifyFatalOnce() {
        guard !fatalNotified else { return }
        fatalNotified = true
        onFatalError()
    }
}

package extension VideoToolboxDecoder {

    /// Selects 8-bit NV12 / 10-bit P010 (or YUV 4:4:4 bi-planar) for VideoToolbox output.
    static func preferredPixelFormat(
        isHdr10: Bool,
        isChroma444: Bool = false,
        formatDescription: CMVideoFormatDescription? = nil
    ) -> OSType {
        let hdr = isHdr10 || formatDescriptionIndicatesHdr10(formatDescription)
        if isChroma444 {
            return hdr
                ? kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
                : kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange
        }
        return hdr
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    static func formatDescriptionIndicatesHdr10(_ formatDescription: CMVideoFormatDescription?) -> Bool {
        guard let formatDescription else { return false }
        if let bits = CMFormatDescriptionGetExtension(
            formatDescription,
            extensionKey: kCMFormatDescriptionExtension_BitsPerComponent
        ) as? NSNumber, bits.intValue >= 10 {
            return true
        }
        if let transfer = CMFormatDescriptionGetExtension(
            formatDescription,
            extensionKey: kCMFormatDescriptionExtension_TransferFunction
        ) as? String, transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) {
            return true
        }
        return false
    }
}

extension VideoToolboxDecoder {

    func makeSampleBuffer(
        from annexB: UnsafeRawBufferPointer,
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
