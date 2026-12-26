// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Hardware-accelerated (with automatic software fallback on Simulator)
/// VideoToolbox H.264 / HEVC (8-bit SDR NV12 and 10-bit HDR10 P010) decoder
/// producing zero-copy Metal-compatible `CVPixelBuffer`s directly into
/// `PictureFrameMailbox` via a zero-allocation C output callback.
///
/// Single-threaded ownership: `submit`, `reset`, and `invalidate` run on the
/// media receive thread; only the async VT output callback runs on VT's decode
/// thread, posting to lock-free `PictureFrameMailbox` and `onDecoded`.
/// Every teardown advances `generation` and drains in-flight async frames via
/// `VTDecompressionSessionWaitForAsynchronousFrames` before invalidating so
/// `DecodeCompletionRing` stays strictly SPSC and no late callback can post
/// after `reset()` or `invalidate()`.
package final class VideoToolboxDecoder {

    private let codec: ScreenVideoCodec
    private let streamHdr10: Bool
    private let callbackContext: DecodeCallbackContext
    private let onFatalError: @Sendable () -> Void

    private var formatDescription: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var sessionIsHdr10 = false
    private var nextMetaSlot = 0
    private var lastVPS: [Data] = []
    private var lastSPS: [Data] = []
    private var lastPPS: [Data] = []
    private var awaitingKeyframe = true
    private var fatalNotified = false

    package init(
        codec: ScreenVideoCodec,
        streamHdr10: Bool = false,
        mailbox: PictureFrameMailbox,
        onDecoded: @escaping @Sendable (DecodedVideoEvent) -> Void,
        onFatalError: @escaping @Sendable () -> Void
    ) {
        self.codec = codec
        self.streamHdr10 = streamHdr10
        callbackContext = DecodeCallbackContext(mailbox: mailbox, onDecoded: onDecoded)
        self.onFatalError = onFatalError
    }

    deinit {
        invalidate()
    }

    /// Selects 10-bit bi-planar P010 (`420YpCbCr10BiPlanarVideoRange`) for HDR10
    /// frames/streams and 8-bit bi-planar NV12 (`420YpCbCr8BiPlanarVideoRange`) for SDR.
    package static func preferredPixelFormat(
        isHdr10: Bool,
        formatDescription: CMVideoFormatDescription? = nil
    ) -> OSType {
        if isHdr10 || formatDescriptionIndicatesHdr10(formatDescription) {
            return kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    package static func formatDescriptionIndicatesHdr10(_ formatDescription: CMVideoFormatDescription?) -> Bool {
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
        isHdr10: Bool = false,
        captureUs: UInt32 = 0,
        encodeUs: UInt32 = 0,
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
        let wantsHdr10 = isHdr10 || streamHdr10 || Self.formatDescriptionIndicatesHdr10(formatDescription)
        if session != nil, wantsHdr10 != sessionIsHdr10 {
            teardownSession()
        }
        if session == nil, !createSession(formatDescription: formatDescription, isHdr10: wantsHdr10) {
            notifyFatalOnce()
            return false
        }
        guard let session,
              let sampleBuffer = Self.makeSampleBuffer(from: annexB, scanned: scanned, format: formatDescription, frame: frame) else
        {
            return false
        }
        let meta = DecodeMeta(
            expectedGeneration: callbackContext.generation.current,
            frame: frame,
            isKeyframe: keyframe,
            isHdr10: wantsHdr10,
            captureUs: captureUs,
            encodeUs: encodeUs,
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
        callbackContext.generation.advance()
        guard let existing = session else { return }
        session = nil
        sessionIsHdr10 = false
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

    private func createSession(formatDescription: CMVideoFormatDescription, isHdr10: Bool) -> Bool {
        let pixelFormat = Self.preferredPixelFormat(isHdr10: isHdr10, formatDescription: formatDescription)
        let pixelAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: Int(pixelFormat),
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        // Prefer hardware decode; VideoToolbox automatically falls back to
        // software decode on iOS Simulator or unsupported hardware.
        let decoderSpec: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true
        ]
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: videoToolboxOutputCallback,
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
        return true
    }

    private func decode(
        sampleBuffer: CMSampleBuffer,
        on session: VTDecompressionSession,
        meta: DecodeMeta
    ) -> Bool {
        let slot = nextMetaSlot & DecodeCallbackContext.slotMask
        nextMetaSlot &+= 1
        callbackContext.storeMeta(meta, at: slot)
        let refCon = UnsafeMutableRawPointer(bitPattern: slot + 1)
        var infoFlags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            frameRefcon: refCon,
            infoFlagsOut: &infoFlags
        )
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
