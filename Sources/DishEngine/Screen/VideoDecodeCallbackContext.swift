// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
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

/// Fixed-capacity per-frame metadata ring shared lock-free between the single
/// submit thread (`ThreadRole.mediaReceive`) and VideoToolbox's static C output
/// callback (`ThreadRole.videoDecode`). Uses an atomic 64-bit occupancy bitmask
/// (`inFlightMask`) so high-fps VideoToolbox stalls can NEVER wrap and overwrite
/// an in-flight `MetaSlot`.
package final class VideoDecodeCallbackContext: Sendable {
    package static let slotCount = 64
    private static let slotMask = slotCount - 1

    struct MetaSlot {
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

    let mailbox: PictureFrameMailbox
    let onDecoded: @Sendable (DecodedVideoEvent) -> Void
    private let generation = Atomic<UInt64>(0)
    private let nextSlot = Atomic<Int>(0)
    private let inFlightMask = Atomic<UInt64>(0)
    private let slotsAddress: Int

    package init(mailbox: PictureFrameMailbox, onDecoded: @escaping @Sendable (DecodedVideoEvent) -> Void) {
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

    package func advanceGeneration() {
        generation.wrappingAdd(1, ordering: .acquiringAndReleasing)
    }

    package func clearInFlightAfterDrain() {
        inFlightMask.store(0, ordering: .releasing)
    }

    package var inFlightCount: Int {
        inFlightMask.load(ordering: .acquiring).nonzeroBitCount
    }

    package func storeMeta(
        frame: UInt32,
        isKeyframe: Bool,
        isHdr10: Bool = false,
        captureUs: UInt32 = 0,
        encodeUs: UInt32 = 0,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        arrivalUs: UInt64,
        submitUs: UInt64
    ) -> UnsafeMutableRawPointer? {
        guard let base = UnsafeMutablePointer<MetaSlot>(bitPattern: slotsAddress) else { return nil }
        let start = nextSlot.load(ordering: .relaxed) & Self.slotMask
        var probe = 0
        while probe < Self.slotCount {
            let idx = (start + probe) & Self.slotMask
            let bit = UInt64(1) << idx
            let mask = inFlightMask.load(ordering: .acquiring)
            if (mask & bit) == 0 {
                let (claimed, _) = inFlightMask.compareExchange(
                    expected: mask,
                    desired: mask | bit,
                    ordering: .acquiringAndReleasing
                )
                if claimed {
                    nextSlot.store((idx + 1) & Self.slotMask, ordering: .relaxed)
                    let gen = generation.load(ordering: .acquiring)
                    base[idx] = MetaSlot(
                        expectedGeneration: gen,
                        frame: frame,
                        isKeyframe: isKeyframe,
                        isHdr10: isHdr10,
                        captureUs: captureUs,
                        encodeUs: encodeUs,
                        sendTimeUs: sendTimeUs,
                        captureAgeUs: captureAgeUs,
                        arrivalUs: arrivalUs,
                        submitUs: submitUs
                    )
                    return UnsafeMutableRawPointer(bitPattern: idx + 1)
                }
                continue
            }
            probe += 1
        }
        return nil
    }

    package func releaseMeta(_ sourceFrameRefCon: UnsafeMutableRawPointer) {
        let encoded = Int(bitPattern: sourceFrameRefCon)
        guard encoded >= 1, encoded <= Self.slotCount else { return }
        let bit = UInt64(1) << (encoded - 1)
        _ = inFlightMask.bitwiseAnd(~bit, ordering: .acquiringAndReleasing)
    }

    func handleOutput(
        sourceFrameRefCon: UnsafeMutableRawPointer?,
        status: OSStatus,
        infoFlags: VTDecodeInfoFlags,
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
        releaseMeta(sourceFrameRefCon)
        guard generation.load(ordering: .acquiring) == meta.expectedGeneration else { return }
        let effectiveStatus: OSStatus = infoFlags.contains(.frameDropped) ? kVTInvalidSessionErr : status
        deliverDecodedFrame(meta: meta, status: effectiveStatus, imageBuffer: imageBuffer)
    }

    private func deliverDecodedFrame(meta: MetaSlot, status: OSStatus, imageBuffer: CVImageBuffer?) {
        let doneUs = monotonicMicrosNow()
        let decodeUs = doneUs > meta.submitUs ? (doneUs - meta.submitUs) : 0
        guard status == noErr, let pixelBuffer = imageBuffer else {
            onDecoded(makeDecodedEvent(meta: meta, isHdr10: meta.isHdr10, decodeUs: decodeUs, width: 0, height: 0, failed: true))
            return
        }
        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let tenBit = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || fmt == kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        let isHdr10 = meta.isHdr10 || tenBit
        if isHdr10 {
            tagHdr10AttachmentsIfAbsent(on: pixelBuffer)
        }
        let cleanRect = CVImageBufferGetCleanRect(pixelBuffer)
        let aperture = ScreenCleanAperture.compute(
            cleanX: cleanRect.origin.x,
            cleanY: cleanRect.origin.y,
            cleanW: cleanRect.width,
            cleanH: cleanRect.height,
            codedWidth: CVPixelBufferGetWidth(pixelBuffer),
            codedHeight: CVPixelBufferGetHeight(pixelBuffer)
        )
        mailbox.post(pixelBuffer, isHdr10: isHdr10)
        onDecoded(makeDecodedEvent(
            meta: meta,
            isHdr10: isHdr10,
            decodeUs: decodeUs,
            width: aperture.visibleWidth,
            height: aperture.visibleHeight,
            failed: false
        ))
    }

    private func makeDecodedEvent(
        meta: MetaSlot,
        isHdr10: Bool,
        decodeUs: UInt64,
        width: Int,
        height: Int,
        failed: Bool
    ) -> DecodedVideoEvent {
        DecodedVideoEvent(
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
            failed: failed
        )
    }
}

/// Checks presence with `CVBufferHasAttachment` (zero CF retain/release on
/// frames already tagged by VideoToolbox) before writing BT.2020 PQ metadata.
private func tagHdr10AttachmentsIfAbsent(on pixelBuffer: CVPixelBuffer) {
    if !CVBufferHasAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey) {
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_2020,
            .shouldPropagate
        )
    }
    if !CVBufferHasAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey) {
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,
            .shouldPropagate
        )
    }
    if !CVBufferHasAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey) {
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferYCbCrMatrixKey,
            kCVImageBufferYCbCrMatrix_ITU_R_2020,
            .shouldPropagate
        )
    }
}

/// Static C-convention VideoToolbox output callback invoked on VT's decode
/// thread with zero per-frame closure/block allocations and strict
/// `autoreleasepool` scoping.
let videoToolboxStaticOutputCallback: VTDecompressionOutputCallback = { refCon, sourceRefCon, status, infoFlags, imageBuffer, _, _ in
    guard let refCon else { return }
    let ctx = Unmanaged<VideoDecodeCallbackContext>.fromOpaque(refCon).takeUnretainedValue()
    autoreleasepool {
        ctx.handleOutput(sourceFrameRefCon: sourceRefCon, status: status, infoFlags: infoFlags, imageBuffer: imageBuffer)
    }
}
