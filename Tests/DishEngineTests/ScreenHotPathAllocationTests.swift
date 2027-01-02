// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import CoreVideo
import Darwin
import Foundation
import Synchronization
import XCTest
@testable import DishCore
@testable import DishEngine

/// Allocation-law and lock-free concurrency tests for the Protocol 6 screen,
/// HDR10, telemetry, and 5 ms Opus audio hot paths:
/// - Zero heap allocations (`malloc` / `calloc` / `realloc`) measured via
///   Darwin's `malloc_logger` on the test thread.
/// - Atomic tagged-pointer `(CVPixelBuffer, isHdr10)` handoff in `PictureFrameMailbox`.
/// - 64-slot `inFlightMask` occupancy guard in `VideoDecodeCallbackContext`.
final class ScreenHotPathAllocationTests: XCTestCase {

    private typealias MallocLoggerFn = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    private static let mallocLogTypeAllocate: UInt32 = 2

    private static let targetThread = Atomic<UInt>(0)
    private static let allocCount = Atomic<Int>(0)

    private static let loggerCallback: MallocLoggerFn = { type, _, _, _, _, _ in
        guard (type & ScreenHotPathAllocationTests.mallocLogTypeAllocate) != 0 else { return }
        let target = ScreenHotPathAllocationTests.targetThread.load(ordering: .relaxed)
        guard target != 0 else { return }
        let current = UInt(bitPattern: pthread_self())
        if current == target {
            ScreenHotPathAllocationTests.allocCount.wrappingAdd(1, ordering: .relaxed)
        }
    }

    private func measureThreadAllocations(_ body: () -> Void) throws -> Int {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else {
            throw XCTSkip("malloc_logger symbol unavailable on this platform")
        }
        let loggerPtr = sym.assumingMemoryBound(to: MallocLoggerFn?.self)
        let previous = loggerPtr.pointee
        Self.allocCount.store(0, ordering: .relaxed)
        Self.targetThread.store(UInt(bitPattern: pthread_self()), ordering: .releasing)
        loggerPtr.pointee = Self.loggerCallback
        defer {
            loggerPtr.pointee = previous
            Self.targetThread.store(0, ordering: .releasing)
        }
        body()
        return Self.allocCount.load(ordering: .acquiring)
    }

    func testMallocLoggerSanityDetectsRealHeapAllocation() throws {
        let count = try measureThreadAllocations {
            let ptr = Darwin.malloc(256)
            Darwin.free(ptr)
        }
        XCTAssertGreaterThanOrEqual(count, 1, "malloc_logger must actively observe heap allocations")
    }

    func testAudioRenderCallbackPerformsZeroHeapAllocations() throws {
        let ring = AudioRingBuffer()
        let samples = [Float](repeating: 0.25, count: 240 * 2)
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            var idx = 0
            while idx < 4 {
                ring.writeInterleavedFloat32(base, frameCount: 240)
                idx += 1
            }
        }
        var out = [Float](repeating: 0, count: 240 * 2)
        out.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            )
            _ = ScreenAudioPlayer.invokeRenderCallbackForTesting(ring: ring, frameCount: 240, bufferList: &list)
        }
        let allocs = try measureThreadAllocations {
            out.withUnsafeMutableBytes { raw in
                var idx = 0
                while idx < 500 {
                    var list = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
                    )
                    let status = ScreenAudioPlayer.invokeRenderCallbackForTesting(ring: ring, frameCount: 240, bufferList: &list)
                    precondition(status == noErr)
                    idx += 1
                }
            }
        }
        XCTAssertEqual(allocs, 0, "CoreAudio render callback must perform 0 heap allocations")
    }

    func testOpusDecoderZeroCopyIngestPerformsZeroHeapAllocations() throws {
        let packets = try OpusAudioToolboxProbeTests.tonePacketsHex.map(OpusAudioToolboxProbeTests.decodeHex)
        let decoder = try XCTUnwrap(Opus5msDecoder())
        let player = ScreenAudioPlayer(onSystemAudioStop: {})
        XCTAssertTrue(player.start(enableHardwareOutput: false))
        defer { player.stop() }
        var warmup = 0
        while warmup < 8 {
            packets[warmup % packets.count].withUnsafeBytes { raw in
                decoder.ingest(seq: UInt32(warmup + 1), primary: raw, previous: nil, into: player)
            }
            warmup += 1
        }
        player.ring.reset()
        let allocs = try measureThreadAllocations {
            var seq: UInt32 = 9
            while seq < 109 {
                let pkt = packets[Int(seq) % packets.count]
                pkt.withUnsafeBytes { raw in
                    decoder.ingest(seq: seq, primary: raw, previous: nil, into: player)
                }
                player.ring.reset()
                seq += 1
            }
        }
        XCTAssertEqual(allocs, 0, "steady-state 5 ms Opus ingest must perform 0 heap allocations")
    }

    func testAnnexBParserSteadyStateInspectAndWritePerformZeroHeapAllocations() throws {
        let annexB = Data([0, 0, 0, 1, 0x41, 0x9A, 0x22, 0x33, 0x44, 0, 0, 1, 0x41, 0x9B, 0x55, 0x66])
        var scanned = ScannedAnnexBFrame()
        scanned.sliceRanges.reserveCapacity(16)
        var outBuf = [UInt8](repeating: 0, count: 64)

        annexB.withUnsafeBytes { raw in
            AnnexBParser.inspect(raw, codec: .h264, into: &scanned)
            outBuf.withUnsafeMutableBytes { dst in
                if let base = dst.baseAddress {
                    AnnexBParser.writeLengthPrefixedSlices(from: raw, ranges: scanned.sliceRanges, into: base)
                }
            }
        }

        var writtenBytes = 0
        let allocs = try measureThreadAllocations {
            annexB.withUnsafeBytes { raw in
                outBuf.withUnsafeMutableBytes { dst in
                    guard let dstBase = dst.baseAddress else { return }
                    var idx = 0
                    while idx < 1000 {
                        AnnexBParser.inspect(raw, codec: .h264, into: &scanned)
                        AnnexBParser.writeLengthPrefixedSlices(from: raw, ranges: scanned.sliceRanges, into: dstBase)
                        writtenBytes = scanned.sampleByteCount
                        idx += 1
                    }
                }
            }
        }
        XCTAssertEqual(writtenBytes, 17)
        XCTAssertEqual(allocs, 0, "steady-state AnnexBParser.inspect + writeLengthPrefixedSlices must perform 0 heap allocations")
    }

    func testFrameStoreZeroCopySlabIngestParityAndLateGapPerformZeroHeapAllocations() throws {
        let frameSize = 4096
        let shardSize = 1024
        let shardPayload = [UInt8](repeating: 0x5A, count: shardSize)
        var store = FrameStore(maxFrameBytes: 65536)
        var gapScratch: [UInt8] = []
        gapScratch.reserveCapacity(ShardPlan.maxBlocks)

        Self.warmUpFrameStore(&store, payload: shardPayload, frameSize: frameSize, gapScratch: &gapScratch)

        var completedFrames = 0
        var totalCompletedBytes = 0
        var hdrCount = 0
        let completeAllocs = try measureThreadAllocations {
            shardPayload.withUnsafeBytes { raw in
                Self.runCompleteFramesWorkload(
                    store: &store,
                    payload: raw,
                    frameSize: frameSize,
                    gapScratch: &gapScratch,
                    completedFrames: &completedFrames,
                    totalBytes: &totalCompletedBytes,
                    hdrCount: &hdrCount
                )
            }
        }
        let parityAllocs = try measureThreadAllocations {
            shardPayload.withUnsafeBytes { raw in
                Self.runParityAndGapSetup(store: &store, payload: raw, frameSize: frameSize)
            }
        }
        var observedGapFrame: UInt32?
        var observedGapNeededCount = 0
        let gapAllocs = try measureThreadAllocations {
            observedGapFrame = store.writeLateGap(nowUs: 205_000, neededBuffer: &gapScratch)
            observedGapNeededCount = gapScratch.count
        }
        XCTAssertEqual(completedFrames, 10)
        XCTAssertEqual(hdrCount, 10)
        XCTAssertEqual(totalCompletedBytes, 10 * frameSize)
        XCTAssertEqual(observedGapFrame, 11)
        XCTAssertGreaterThan(observedGapNeededCount, 0)
        XCTAssertEqual(completeAllocs, 0, "FrameStore full 4/4 completion must perform 0 heap allocations")
        XCTAssertEqual(parityAllocs, 0, "FrameStore parity shard ingest must perform 0 heap allocations")
        XCTAssertEqual(gapAllocs, 0, "FrameStore writeLateGap must perform 0 heap allocations")
    }

    func testScreenTelemetrySeqlockWriteAndReadPerformZeroHeapAllocations() throws {
        let seqlock = ScreenTelemetrySeqlock()
        let sample = ScreenTelemetryHotValues(
            captureUs: 540,
            encodeUs: 980,
            hostQueueUs: 120,
            networkRttUs: 4200,
            networkOneWayUs: 2100,
            jitterUs: 150,
            clientDecodeUs: 760,
            clientPipelineUs: 1400,
            fps: 120,
            bitrateBps: 24_000_000,
            lossPerMillion: 0,
            framesDropped: 0,
            hdr10Active: true
        )
        seqlock.write(sample)
        _ = seqlock.readHotValues()

        var observedCapture = 0
        let allocs = try measureThreadAllocations {
            var idx = 0
            while idx < 1000 {
                seqlock.write(sample)
                if let hot = seqlock.readHotValues() {
                    observedCapture = hot.captureUs
                }
                idx += 1
            }
        }
        XCTAssertEqual(observedCapture, 540)
        XCTAssertEqual(allocs, 0, "ScreenTelemetrySeqlock write/read must perform 0 heap allocations")
    }

    func testPictureFrameMailboxPacksHdr10FlagAtomicallyInPointerTagAndClearsCleanly() throws {
        let sdrBuf = try Self.makePixelBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let hdrTaggedBuf = try Self.makePixelBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let mailbox = PictureFrameMailbox()

        mailbox.post(sdrBuf, isHdr10: false)
        XCTAssertFalse(mailbox.isLatestHdr10)
        let first = try XCTUnwrap(mailbox.takeLatestFrame())
        XCTAssertTrue(first.buffer === sdrBuf)
        XCTAssertFalse(first.isHdr10)
        XCTAssertNil(mailbox.takeLatest())

        // Overwrite an unconsumed HDR10-tagged buffer with SDR, verifying masked release.
        mailbox.post(hdrTaggedBuf, isHdr10: true)
        XCTAssertTrue(mailbox.isLatestHdr10)
        mailbox.post(sdrBuf, isHdr10: false)
        XCTAssertFalse(mailbox.isLatestHdr10)
        let second = try XCTUnwrap(mailbox.takeLatestFrame())
        XCTAssertTrue(second.buffer === sdrBuf)
        XCTAssertFalse(second.isHdr10)

        // Clear an unconsumed HDR10-tagged buffer, verifying masked release & flag clear.
        mailbox.post(hdrTaggedBuf, isHdr10: true)
        XCTAssertTrue(mailbox.isLatestHdr10)
        mailbox.clear()
        XCTAssertFalse(mailbox.isLatestHdr10)
        XCTAssertNil(mailbox.takeLatestFrame())

        // Concurrent SDR <-> HDR10 transitions must NEVER tear buffer identity from isHdr10.
        try verifyAtomicHdr10Pairing(mailbox: mailbox, sdrBuf: sdrBuf, hdrTaggedBuf: hdrTaggedBuf)
    }

    func testVideoDecodeCallbackContextGuardsAll64SlotsWithInFlightMask() {
        let mailbox = PictureFrameMailbox()
        let context = VideoDecodeCallbackContext(mailbox: mailbox, onDecoded: { _ in })
        var refs: [UnsafeMutableRawPointer] = []
        for idx in 0 ..< VideoDecodeCallbackContext.slotCount {
            let ref = context.storeMeta(
                frame: UInt32(idx + 1),
                isKeyframe: idx == 0,
                isHdr10: (idx & 1) == 0,
                captureUs: 500,
                encodeUs: 900,
                sendTimeUs: 1000,
                captureAgeUs: 1600,
                arrivalUs: 2000,
                submitUs: 2100
            )
            XCTAssertNotNil(ref, "slot \(idx) must claim cleanly while free")
            if let ref {
                refs.append(ref)
            }
        }
        XCTAssertEqual(context.inFlightCount, VideoDecodeCallbackContext.slotCount)
        XCTAssertNil(
            context.storeMeta(
                frame: 999,
                isKeyframe: false,
                sendTimeUs: 0,
                captureAgeUs: 0,
                arrivalUs: 0,
                submitUs: 0
            ),
            "65th concurrent storeMeta must return nil instead of overwriting an in-flight slot"
        )
        context.releaseMeta(refs[0])
        XCTAssertEqual(context.inFlightCount, VideoDecodeCallbackContext.slotCount - 1)
        let reclaimed = context.storeMeta(
            frame: 1000,
            isKeyframe: false,
            sendTimeUs: 0,
            captureAgeUs: 0,
            arrivalUs: 0,
            submitUs: 0
        )
        XCTAssertEqual(reclaimed, refs[0], "released slot must become immediately reclaimable")
        context.clearInFlightAfterDrain()
        XCTAssertEqual(context.inFlightCount, 0)
    }
}

private final class HdrPairingCheckState: Sendable {
    let done = Atomic<Bool>(false)
    let torn = Atomic<UInt64>(0)
    let taken = Atomic<UInt64>(0)
}

private extension ScreenHotPathAllocationTests {

    func verifyAtomicHdr10Pairing(
        mailbox: PictureFrameMailbox,
        sdrBuf: CVPixelBuffer,
        hdrTaggedBuf: CVPixelBuffer
    ) throws {
        let sdrAddr = Int(bitPattern: Unmanaged.passUnretained(sdrBuf).toOpaque())
        let hdrAddr = Int(bitPattern: Unmanaged.passUnretained(hdrTaggedBuf).toOpaque())
        let state = HdrPairingCheckState()
        let group = DispatchGroup()
        group.enter()
        let reader = Thread {
            defer { group.leave() }
            while !state.done.load(ordering: .acquiring) {
                if let frame = mailbox.takeLatestFrame() {
                    state.taken.wrappingAdd(1, ordering: .relaxed)
                    let addr = Int(bitPattern: Unmanaged.passUnretained(frame.buffer).toOpaque())
                    let expectedHdr = (addr == hdrAddr)
                    if (addr != sdrAddr && addr != hdrAddr) || frame.isHdr10 != expectedHdr {
                        state.torn.wrappingAdd(1, ordering: .relaxed)
                    }
                }
            }
        }
        reader.start()
        for step in 0 ..< 20000 {
            if (step & 1) == 0 {
                mailbox.post(sdrBuf, isHdr10: false)
            } else {
                mailbox.post(hdrTaggedBuf, isHdr10: true)
            }
        }
        state.done.store(true, ordering: .releasing)
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        mailbox.clear()
        XCTAssertEqual(state.torn.load(ordering: .acquiring), 0, "tagged pointer exchange must never produce a torn (buffer, isHdr10) pair")
        XCTAssertGreaterThan(state.taken.load(ordering: .acquiring), 0)
    }

    static func makePixelBuffer(format: OSType) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, 32, 32, format, nil, &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        return try XCTUnwrap(buffer)
    }

    static func warmUpFrameStore(_ store: inout FrameStore, payload: [UInt8], frameSize: Int, gapScratch: inout [UInt8]) {
        payload.withUnsafeBytes { raw in
            var frame: UInt32 = 1
            while frame <= 4 {
                var shard: UInt16 = 0
                while shard < 4 {
                    let header = makeVideoHeader(frame: frame, shard: shard, frameSize: frameSize)
                    store.ingestVideo(header, payload: raw, arrivalUs: UInt64(frame) * 16000) { _, _ in }
                    shard += 1
                }
                _ = store.writeLateGap(nowUs: UInt64(frame) * 16000 + 500, neededBuffer: &gapScratch)
                frame += 1
            }
            store.ingestVideo(makeVideoHeader(frame: 5, shard: 0, frameSize: frameSize), payload: raw, arrivalUs: 100_000) { _, _ in }
            store.ingestVideo(makeVideoHeader(frame: 6, shard: 0, frameSize: frameSize), payload: raw, arrivalUs: 100_100) { _, _ in }
            _ = store.writeLateGap(nowUs: 105_000, neededBuffer: &gapScratch)
            gapScratch.removeAll(keepingCapacity: true)
        }
        store.resetVideoState(maxFrameBytes: 65536)
    }

    static func runCompleteFramesWorkload(
        store: inout FrameStore,
        payload raw: UnsafeRawBufferPointer,
        frameSize: Int,
        gapScratch: inout [UInt8],
        completedFrames: inout Int,
        totalBytes: inout Int,
        hdrCount: inout Int
    ) {
        var frame: UInt32 = 1
        while frame <= 10 {
            var shard: UInt16 = 0
            while shard < 4 {
                let header = makeVideoHeader(frame: frame, shard: shard, frameSize: frameSize)
                store.ingestVideo(header, payload: raw, arrivalUs: UInt64(frame) * 16000) { meta, bytes in
                    completedFrames += 1
                    totalBytes += bytes.count
                    if meta.isHdr10, meta.captureUs == 540, meta.encodeUs == 980 {
                        hdrCount += 1
                    }
                }
                shard += 1
            }
            _ = store.writeLateGap(nowUs: UInt64(frame) * 16000 + 500, neededBuffer: &gapScratch)
            frame += 1
        }
    }

    static func runParityAndGapSetup(store: inout FrameStore, payload raw: UnsafeRawBufferPointer, frameSize: Int) {
        let first = makeVideoHeader(frame: 11, shard: 0, frameSize: frameSize)
        store.ingestVideo(first, payload: raw, arrivalUs: 200_000) { _, _ in }
        let parity = makeVideoHeader(frame: 11, shard: 4, frameSize: frameSize)
        store.ingestVideo(parity, payload: raw, arrivalUs: 200_100) { _, _ in }
        let next = makeVideoHeader(frame: 12, shard: 0, frameSize: frameSize)
        store.ingestVideo(next, payload: raw, arrivalUs: 200_200) { _, _ in }
    }

    static func makeVideoHeader(frame: UInt32, shard: UInt16, frameSize: Int) -> ScreenWire.VideoHeader {
        ScreenWire.VideoHeader(
            flags: MediaFlags.videoKeyframe | MediaFlags.videoHdr10,
            capture10us: 54,
            frame: frame,
            refFrame: 0,
            frameBytes: UInt32(frameSize),
            dataShards: 4,
            parityShards: 1,
            shard: shard,
            encode10us: 98,
            sendTimeUs: frame * 16000,
            captureAgeUs: 1800
        )
    }
}
