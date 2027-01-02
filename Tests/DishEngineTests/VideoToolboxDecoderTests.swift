// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import VideoToolbox
import XCTest
@testable import DishEngine

/// Tests Annex B parsing, hardware capability probes, and real VideoToolbox
/// H.264 encode -> Annex B -> `VideoToolboxDecoder` -> zero-copy `PictureFrameMailbox`
/// round-trip on iOS Simulator.
final class VideoToolboxDecoderTests: XCTestCase {

    func testAnnexBParserSplitsH264ParameterSetsAndSlices() {
        let sps = Data([0x67, 0x42, 0x00, 0x1E])
        let pps = Data([0x68, 0xCE, 0x38, 0x80])
        let idr = Data([0x65, 0x88, 0x84, 0x21, 0xA0])
        let annexB = Data([0, 0, 0, 1]) + sps + Data([0, 0, 1]) + pps + Data([0, 0, 0, 1]) + idr

        let parsed = AnnexBParser.parse(annexB, codec: .h264)
        XCTAssertEqual(parsed.sps, [sps])
        XCTAssertEqual(parsed.pps, [pps])
        XCTAssertTrue(parsed.isKeyframe)
        XCTAssertEqual(parsed.sampleData, Data([0, 0, 0, 5]) + idr)
    }

    func testAnnexBParserSplitsHEVCParameterSetsAndSlices() {
        let vps = Data([0x40, 0x01, 0x0C, 0x01]) // NAL type 32
        let sps = Data([0x42, 0x01, 0x01, 0x01]) // NAL type 33
        let pps = Data([0x44, 0x01, 0xC1, 0x72]) // NAL type 34
        let idr = Data([0x26, 0x01, 0xAF, 0x00]) // NAL type 19 (IDR_W_RADL)
        let annexB = Data([0, 0, 0, 1]) + vps + Data([0, 0, 0, 1]) + sps + Data([0, 0, 0, 1]) + pps + Data([0, 0, 0, 1]) + idr

        let parsed = AnnexBParser.parse(annexB, codec: .hevc)
        XCTAssertEqual(parsed.vps, [vps])
        XCTAssertEqual(parsed.sps, [sps])
        XCTAssertEqual(parsed.pps, [pps])
        XCTAssertTrue(parsed.isKeyframe)
        XCTAssertEqual(parsed.sampleData, Data([0, 0, 0, 4]) + idr)
    }

    func testHardwareCapsAdvertiseValidCodecsAndAeads() {
        let codecs = ScreenHardwareCaps.supportedVideoCodecs()
        XCTAssertTrue(codecs.contains("h264"))
        XCTAssertFalse(codecs.contains("h265"), "wire codec name must be 'hevc', never 'h265'")
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) {
            XCTAssertEqual(codecs, ["hevc", "h264"])
        } else {
            XCTAssertEqual(codecs, ["h264"])
        }
        let aeads = ScreenHardwareCaps.supportedAeads()
        XCTAssertTrue(aeads.contains("chacha20poly1305"))
        if ScreenHardwareCaps.supportsHardwareAES() {
            XCTAssertEqual(aeads.first, "aes256gcm")
        }
        let salt = ScreenHardwareCaps.randomViewerSalt()
        XCTAssertEqual(salt.count, 16)
    }

    func testVideoToolboxDecoderDecodesRealH264AnnexBFramesIntoMailbox() throws {
        let encodedFrames = try Self.encodeTwoH264AnnexBFrames(width: 320, height: 240)
        XCTAssertEqual(encodedFrames.count, 2)

        let mailbox = PictureFrameMailbox()
        let decodedEvents = Locked<[DecodedVideoEvent]>([])
        let done = expectation(description: "two frames decoded")
        done.expectedFulfillmentCount = 2

        let decoder = VideoToolboxDecoder(
            codec: .h264,
            mailbox: mailbox,
            onDecoded: { event in
                decodedEvents.mutate { $0.append(event) }
                done.fulfill()
            },
            onFatalError: {
                XCTFail("unexpected fatal error")
            }
        )
        defer { decoder.invalidate() }

        let now = monotonicMicrosNow()
        XCTAssertTrue(decoder.submit(frame: 1, annexB: encodedFrames[0], isKeyframe: true, arrivalUs: now, submitUs: now))
        XCTAssertTrue(decoder.submit(frame: 2, annexB: encodedFrames[1], isKeyframe: false, arrivalUs: now + 16000, submitUs: now + 16000))

        wait(for: [done], timeout: 5)

        let events = decodedEvents.get()
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.allSatisfy { !$0.failed && $0.width == 320 && $0.height == 240 })
        XCTAssertEqual(mailbox.framesPosted, 2)

        let latest = try XCTUnwrap(mailbox.takeLatest())
        XCTAssertEqual(CVPixelBufferGetWidth(latest), 320)
        XCTAssertEqual(CVPixelBufferGetHeight(latest), 240)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(latest), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        XCTAssertNil(mailbox.takeLatest(), "takeLatest consumes the slot")

        // Reset drops non-keyframes until the next keyframe arrives.
        decoder.reset()
        XCTAssertFalse(decoder.submit(frame: 3, annexB: encodedFrames[1], isKeyframe: false, arrivalUs: now, submitUs: now))

        // Parameter-set-only packet (empty sampleData) with isKeyframe=true must NOT clear awaitingKeyframe.
        let keyParsed = AnnexBParser.parse(encodedFrames[0], codec: .h264)
        var paramOnly = Data()
        for set in keyParsed.sps + keyParsed.pps {
            paramOnly.append(Data([0, 0, 0, 1]))
            paramOnly.append(set)
        }
        XCTAssertFalse(decoder.submit(frame: 4, annexB: paramOnly, isKeyframe: true, arrivalUs: now, submitUs: now))
        XCTAssertFalse(decoder.submit(frame: 5, annexB: encodedFrames[1], isKeyframe: false, arrivalUs: now, submitUs: now))
    }

    func testVideoToolboxDecoderDrainsAndDropsStaleCallbacksOnInvalidate() throws {
        let encodedFrames = try Self.encodeTwoH264AnnexBFrames(width: 320, height: 240)
        let mailbox = PictureFrameMailbox()
        let lateCount = Locked<UInt64>(0)
        let invalidated = Locked(false)

        let decoder = VideoToolboxDecoder(
            codec: .h264,
            mailbox: mailbox,
            onDecoded: { _ in
                if invalidated.get() {
                    lateCount.mutate { $0 += 1 }
                }
            },
            onFatalError: {}
        )
        let now = monotonicMicrosNow()
        XCTAssertTrue(decoder.submit(frame: 1, annexB: encodedFrames[0], isKeyframe: true, arrivalUs: now, submitUs: now))
        decoder.invalidate()
        invalidated.set(true)
        mailbox.clear()
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(lateCount.get(), 0, "invalidate must drain async frames so no late callback fires")
        XCTAssertNil(mailbox.takeLatest(), "no stale pixel buffer may post after invalidate + clear")
    }

    func testVideoToolboxDecoderDecodesRealHEVCAnnexBFramesIfEncoderAvailable() throws {
        guard let encodedFrames = try Self.encodeTwoHEVCAnnexBFramesIfSupported(width: 320, height: 240) else {
            return
        }
        XCTAssertEqual(encodedFrames.count, 2)
        let mailbox = PictureFrameMailbox()
        let decoded = Locked<[DecodedVideoEvent]>([])
        let done = expectation(description: "two HEVC frames decoded")
        done.expectedFulfillmentCount = 2

        let decoder = VideoToolboxDecoder(
            codec: .hevc,
            mailbox: mailbox,
            onDecoded: { event in
                decoded.mutate { $0.append(event) }
                done.fulfill()
            },
            onFatalError: { XCTFail("unexpected fatal HEVC decode error") }
        )
        defer { decoder.invalidate() }

        let now = monotonicMicrosNow()
        XCTAssertTrue(decoder.submit(frame: 1, annexB: encodedFrames[0], isKeyframe: true, arrivalUs: now, submitUs: now))
        XCTAssertTrue(decoder.submit(frame: 2, annexB: encodedFrames[1], isKeyframe: false, arrivalUs: now + 16000, submitUs: now + 16000))
        wait(for: [done], timeout: 5)
        XCTAssertTrue(decoded.get().allSatisfy { !$0.failed && $0.width == 320 && $0.height == 240 })
        XCTAssertNotNil(mailbox.takeLatest())
    }

    func testVideoDecodeCallbackContextGuardsAll64InFlightSlotsAgainstWrapOverwrite() throws {
        let context = VideoDecodeCallbackContext(mailbox: PictureFrameMailbox(), onDecoded: { _ in })
        var refs: [UnsafeMutableRawPointer] = []
        refs.reserveCapacity(VideoDecodeCallbackContext.slotCount)

        for frame in UInt32(1) ... UInt32(VideoDecodeCallbackContext.slotCount) {
            let ref = try XCTUnwrap(
                context.storeMeta(frame: frame, isKeyframe: frame == 1, sendTimeUs: 0, captureAgeUs: 0, arrivalUs: 100, submitUs: 100),
                "slot \(frame) must be claimable"
            )
            refs.append(ref)
        }
        XCTAssertEqual(context.inFlightCount, VideoDecodeCallbackContext.slotCount)
        XCTAssertNil(
            context.storeMeta(frame: 999, isKeyframe: false, sendTimeUs: 0, captureAgeUs: 0, arrivalUs: 100, submitUs: 100),
            "65th in-flight submit must fail cleanly rather than overwriting an active MetaSlot"
        )

        context.releaseMeta(refs[7])
        XCTAssertEqual(context.inFlightCount, VideoDecodeCallbackContext.slotCount - 1)
        let reused = try XCTUnwrap(
            context.storeMeta(frame: 1000, isKeyframe: false, sendTimeUs: 0, captureAgeUs: 0, arrivalUs: 100, submitUs: 100),
            "releasing an in-flight slot must allow immediate reuse"
        )
        XCTAssertEqual(reused, refs[7])
        context.clearInFlightAfterDrain()
        XCTAssertEqual(context.inFlightCount, 0)
    }

    func testPreferredPixelFormatSelectsP010ForHdr10AndPropagatesTimingsThroughCCallback() throws {
        XCTAssertEqual(
            VideoToolboxDecoder.preferredPixelFormat(isHdr10: true),
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        )
        XCTAssertEqual(
            VideoToolboxDecoder.preferredPixelFormat(isHdr10: false),
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        )

        let encodedFrames = try Self.encodeTwoH264AnnexBFrames(width: 320, height: 240)
        let mailbox = PictureFrameMailbox()
        let decodedEvents = Locked<[DecodedVideoEvent]>([])
        let done = expectation(description: "frame decoded with timings")

        let decoder = VideoToolboxDecoder(
            codec: .h264,
            mailbox: mailbox,
            onDecoded: { event in
                decodedEvents.mutate { $0.append(event) }
                done.fulfill()
            },
            onFatalError: { XCTFail("unexpected fatal error") }
        )
        defer { decoder.invalidate() }

        let now = monotonicMicrosNow()
        XCTAssertTrue(decoder.submit(
            frame: 7,
            annexB: encodedFrames[0],
            isKeyframe: true,
            isHdr10: false,
            captureUs: 640,
            encodeUs: 1120,
            sendTimeUs: 50000,
            captureAgeUs: 2000,
            arrivalUs: now,
            submitUs: now
        ))
        wait(for: [done], timeout: 5)
        let event = try XCTUnwrap(decodedEvents.get().first)
        XCTAssertFalse(event.failed)
        XCTAssertEqual(event.frame, 7)
        XCTAssertEqual(event.captureUs, 640)
        XCTAssertEqual(event.encodeUs, 1120)
        XCTAssertFalse(event.isHdr10)
    }

    // MARK: - H.264 / HEVC Annex B Test Vector Producer
}

extension VideoToolboxDecoderTests {

    static func encodeTwoH264AnnexBFrames(width: Int32, height: Int32) throws -> [Data] {
        var session: VTCompressionSession?
        let createStatus = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        XCTAssertEqual(createStatus, noErr)
        let encoder = try XCTUnwrap(session)
        defer { VTCompressionSessionInvalidate(encoder) }

        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTCompressionSessionPrepareToEncodeFrames(encoder)

        let output = Locked<[Data]>([])
        for index in 0 ..< 2 {
            let pixelBuffer = try makeNV12TestBuffer(width: Int(width), height: Int(height), luma: UInt8(60 + index * 40))
            let pts = CMTime(value: CMTimeValue(index * 1500), timescale: 90000)
            let props: CFDictionary? = index == 0 ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary) : nil
            let status = VTCompressionSessionEncodeFrame(
                encoder,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: pts,
                duration: .invalid,
                frameProperties: props,
                infoFlagsOut: nil
            ) { encodeStatus, _, sampleBuffer in
                guard encodeStatus == noErr, let sampleBuffer else { return }
                if let annexB = sampleBufferToH264AnnexB(sampleBuffer) {
                    output.mutate { $0.append(annexB) }
                }
            }
            XCTAssertEqual(status, noErr)
        }
        VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
        return output.get()
    }

    private static func makeNV12TestBuffer(width: Int, height: Int, luma: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            nil,
            &buffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            memset(yBase, Int32(luma), bytesPerRow * height)
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) {
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
            memset(uvBase, 128, bytesPerRow * (height / 2))
        }
        return pixelBuffer
    }

    private static func sampleBufferToH264AnnexB(_ sampleBuffer: CMSampleBuffer) -> Data? {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        var out = Data()
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let isNotSync = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        if !isNotSync {
            appendH264ParameterSets(from: format, into: &out)
        }
        guard appendAVCCNals(from: dataBuffer, into: &out) else { return nil }
        return out
    }

    private static func appendH264ParameterSets(from format: CMVideoFormatDescription, into out: inout Data) {
        let startCode = Data([0, 0, 0, 1])
        var setCount = 0
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &setCount,
            nalUnitHeaderLengthOut: nil
        )
        for idx in 0 ..< setCount {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format,
                parameterSetIndex: idx,
                parameterSetPointerOut: &ptr,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            ) == noErr, let ptr {
                out.append(startCode)
                out.append(ptr, count: size)
            }
        }
    }

    private static func appendAVCCNals(from dataBuffer: CMBlockBuffer, into out: inout Data) -> Bool {
        let startCode = Data([0, 0, 0, 1])
        var totalLength = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        ) == kCMBlockBufferNoErr, let base = dataPointer else { return false }

        var offset = 0
        while offset + 4 <= totalLength {
            var nalLenBE: UInt32 = 0
            memcpy(&nalLenBE, base.advanced(by: offset), 4)
            let nalLen = Int(UInt32(bigEndian: nalLenBE))
            offset += 4
            guard offset + nalLen <= totalLength else { break }
            out.append(startCode)
            out.append(UnsafeRawPointer(base.advanced(by: offset)).assumingMemoryBound(to: UInt8.self), count: nalLen)
            offset += nalLen
        }
        return true
    }

    private static func encodeTwoHEVCAnnexBFramesIfSupported(width: Int32, height: Int32) throws -> [Data]? {
        var session: VTCompressionSession?
        let createStatus = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard createStatus == noErr, let encoder = session else { return nil }
        defer { VTCompressionSessionInvalidate(encoder) }

        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTCompressionSessionPrepareToEncodeFrames(encoder)

        let output = Locked<[Data]>([])
        for index in 0 ..< 2 {
            let pixelBuffer = try makeNV12TestBuffer(width: Int(width), height: Int(height), luma: UInt8(60 + index * 40))
            let pts = CMTime(value: CMTimeValue(index * 1500), timescale: 90000)
            let props: CFDictionary? = index == 0 ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary) : nil
            let status = VTCompressionSessionEncodeFrame(
                encoder,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: pts,
                duration: .invalid,
                frameProperties: props,
                infoFlagsOut: nil
            ) { encodeStatus, _, sampleBuffer in
                guard encodeStatus == noErr, let sampleBuffer else { return }
                if let annexB = sampleBufferToHEVCAnnexB(sampleBuffer) {
                    output.mutate { $0.append(annexB) }
                }
            }
            guard status == noErr else { return nil }
        }
        VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
        let frames = output.get()
        return frames.count == 2 ? frames : nil
    }

    private static func sampleBufferToHEVCAnnexB(_ sampleBuffer: CMSampleBuffer) -> Data? {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        var out = Data()
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let isNotSync = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        if !isNotSync {
            appendHEVCParameterSets(from: format, into: &out)
        }
        guard appendAVCCNals(from: dataBuffer, into: &out) else { return nil }
        return out
    }

    private static func appendHEVCParameterSets(from format: CMVideoFormatDescription, into out: inout Data) {
        let startCode = Data([0, 0, 0, 1])
        var setCount = 0
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            format,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &setCount,
            nalUnitHeaderLengthOut: nil
        )
        for idx in 0 ..< setCount {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                format,
                parameterSetIndex: idx,
                parameterSetPointerOut: &ptr,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            ) == noErr, let ptr {
                out.append(startCode)
                out.append(ptr, count: size)
            }
        }
    }
}
