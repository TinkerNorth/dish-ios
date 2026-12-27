// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import Darwin
import Foundation
import Synchronization
import XCTest
@testable import DishCore
@testable import DishEngine

/// Allocation-law tests proving ZERO heap allocations (`malloc` / `calloc` /
/// `realloc`) on every steady-state real-time and hot-path lane in `dish-ios`,
/// measured via Darwin's `malloc_logger` filtered strictly to the test thread.
/// Uses `while` loops inside measurement closures so Swift `-Onone` debug builds
/// never incur `IndexingIterator` coroutine-frame allocations from the test loop.
final class HotPathAllocationTests: XCTestCase {

    private typealias MallocLoggerFn = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    private static let mallocLogTypeAllocate: UInt32 = 2

    private static let targetThread = Atomic<UInt>(0)
    private static let allocCount = Atomic<Int>(0)

    private static let loggerCallback: MallocLoggerFn = { type, _, _, _, _, _ in
        guard (type & HotPathAllocationTests.mallocLogTypeAllocate) != 0 else { return }
        let target = HotPathAllocationTests.targetThread.load(ordering: .relaxed)
        guard target != 0 else { return }
        let current = UInt(bitPattern: pthread_self())
        if current == target {
            HotPathAllocationTests.allocCount.wrappingAdd(1, ordering: .relaxed)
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

    func testOutboundTxRingEnqueueDequeuePerformsZeroHeapAllocations() throws {
        let ring = OutboundTxRing()
        let report = GamepadReport(buttons: 0x001F, lt: 120, rt: 200, lx: 1024, ly: -512, rx: 256, ry: -256)
        let payloadCount = 17
        ring.enqueue(msgType: ProtocolConstants.msgInput, payloadCount: payloadCount) { buf in
            Encoders.writeInputPayload(controllerIndex: 0, report: report, settledVersion: 6, into: buf)
        }
        ring.dequeue { _, _ in }

        var drained = 0
        let allocs = try measureThreadAllocations {
            var idx = 0
            while idx < 1000 {
                let ok = ring.enqueue(msgType: ProtocolConstants.msgInput, payloadCount: payloadCount) { buf in
                    Encoders.writeInputPayload(controllerIndex: 0, report: report, settledVersion: 6, into: buf)
                }
                precondition(ok)
                let popped = ring.dequeue { msgType, inner in
                    if msgType == ProtocolConstants.msgInput, inner.count == ProtocolConstants.innerHeaderSize + payloadCount {
                        drained += 1
                    }
                }
                precondition(popped)
                idx += 1
            }
        }
        XCTAssertEqual(drained, 1000)
        XCTAssertEqual(allocs, 0, "OutboundTxRing enqueue/dequeue must perform 0 heap allocations")
    }

    func testPadFeedPublishAndRecordReadPerformZeroHeapAllocations() throws {
        let sink = NullPadSink()
        let feed = PadFeed(deviceId: "pad-0", lastInputMs: AtomicInt(0), sent: AtomicCounter())
        feed.post(route: Route(sink: sink, slot: SlotIndex(0), flags: ForwardingFlags()))
        let reportA = GamepadReport(buttons: 1, rx: 100)
        let reportB = GamepadReport(buttons: 2, rx: 200)
        let motion = MotionSample(gyroX: 1, gyroY: 2, gyroZ: 3, accelX: 0, accelY: 0, accelZ: 8192)
        let touch = TouchpadSample(finger0: TouchpadFinger(active: true, id: 1, x: 500, y: -500), finger1: .none, buttonPressed: false)

        feed.publishIfChanged(reportA)
        feed.publishMotion(motion)
        feed.publishTouchpad(touch)
        feed.publishLentTouchpad(touch)
        _ = feed.record.read()

        let allocs = try measureThreadAllocations {
            var idx = 0
            while idx < 1000 {
                feed.publishIfChanged((idx & 1) == 0 ? reportA : reportB)
                feed.publishMotion(motion)
                feed.publishTouchpad(touch)
                feed.publishLentTouchpad(touch)
                _ = feed.record.read()
                idx += 1
            }
        }
        XCTAssertEqual(allocs, 0, "PadFeed hot publish (including lent touchpad) + PadRecord.read must perform 0 heap allocations")
    }

    func testPlayerLedsAndTriggerEffectsParsePerformZeroHeapAllocations() throws {
        let ledData = Data([0, 0b00101])
        let triggerData = Data([0, 0x21, 0xFF, 0x03, 0x12, 0x34, 0x56, 0x78, 0, 0, 0, 0, 0x25, 0x01, 0x02, 0x07, 0, 0, 0, 0, 0, 0, 0])
        _ = PlayerLedsCommand.parse(ledData)
        _ = TriggerEffectsCommand.parse(triggerData)

        let allocs = try measureThreadAllocations {
            var idx = 0
            while idx < 1000 {
                let leds = PlayerLedsCommand.parse(ledData)
                let triggers = TriggerEffectsCommand.parse(triggerData)
                precondition(leds != nil && triggers != nil)
                idx += 1
            }
        }
        XCTAssertEqual(allocs, 0, "PlayerLedsCommand.parse & TriggerEffectsCommand.parse must perform 0 heap allocations")
    }

    func testAnnexBParserSteadyStateInspectAndWritePerformZeroHeapAllocations() throws {
        // Two steady-state non-IDR H.264 slices (no VPS/SPS/PPS reallocs).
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

    func testFrameStoreFullCompletionParityAndLateGapPerformZeroHeapAllocations() throws {
        var store = FrameStore(maxFrameBytes: 65536)
        let frameSize = 4000
        let plan = try XCTUnwrap(ShardPlan(frameBytes: frameSize, dataShards: 4))
        let shardPayload = [UInt8](repeating: 0x5A, count: plan.shardSize)
        var gapScratch: [UInt8] = []
        gapScratch.reserveCapacity(ShardPlan.maxBlocks)
        Self.warmUpFrameStore(&store, payload: shardPayload, frameSize: frameSize, gapScratch: &gapScratch)

        var completedFrames = 0
        var totalCompletedBytes = 0
        let completeAllocs = try measureThreadAllocations {
            shardPayload.withUnsafeBytes { raw in
                Self.runCompleteFramesWorkload(
                    store: &store,
                    payload: raw,
                    frameSize: frameSize,
                    gapScratch: &gapScratch,
                    completedFrames: &completedFrames,
                    totalBytes: &totalCompletedBytes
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
        XCTAssertEqual(completedFrames, 10, "all 10 frames must complete through drainDecodableBytes zero-copy")
        XCTAssertEqual(totalCompletedBytes, 10 * frameSize)
        XCTAssertEqual(observedGapFrame, 11, "lateGap must report the real incomplete frame 11")
        XCTAssertGreaterThan(observedGapNeededCount, 0, "lateGap must populate needed-per-block counts")
        XCTAssertEqual(completeAllocs, 0, "FrameStore full 4/4 completion through drainDecodableBytes must perform 0 heap allocations")
        XCTAssertEqual(parityAllocs, 0, "FrameStore parity shard ingest must perform 0 heap allocations")
        XCTAssertEqual(gapAllocs, 0, "FrameStore writeLateGap with an actual gap must perform 0 heap allocations")
    }
}

private extension HotPathAllocationTests {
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
        totalBytes: inout Int
    ) {
        var frame: UInt32 = 1
        while frame <= 10 {
            var shard: UInt16 = 0
            while shard < 4 {
                let header = makeVideoHeader(frame: frame, shard: shard, frameSize: frameSize)
                store.ingestVideo(header, payload: raw, arrivalUs: UInt64(frame) * 16000) { _, bytes in
                    completedFrames += 1
                    totalBytes += bytes.count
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
            flags: MediaFlags.videoKeyframe,
            frame: frame,
            refFrame: 0,
            frameBytes: UInt32(frameSize),
            dataShards: 4,
            parityShards: 1,
            shard: shard,
            sendTimeUs: frame * 16000,
            captureAgeUs: 500
        )
    }
}

private final class NullPadSink: PadSink, Sendable {
    func send(_: GamepadReport, slot _: SlotIndex) {}
    func send(_: MotionSample, timestampDeltaUs _: UInt32, slot _: SlotIndex) {}
    func send(_: TouchpadSample, eventTimeMs _: UInt32, slot _: SlotIndex) {}
    func send(battery _: BatteryReading, slot _: SlotIndex) {}
}
