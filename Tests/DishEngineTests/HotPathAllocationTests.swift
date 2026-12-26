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
        _ = feed.record.read()

        let allocs = try measureThreadAllocations {
            var idx = 0
            while idx < 1000 {
                feed.publishIfChanged((idx & 1) == 0 ? reportA : reportB)
                feed.publishMotion(motion)
                feed.publishTouchpad(touch)
                _ = feed.record.read()
                idx += 1
            }
        }
        XCTAssertEqual(allocs, 0, "PadFeed hot publish + PadRecord.read must perform 0 heap allocations")
    }

    func testPlayerLedsParsePerformsZeroHeapAllocations() throws {
        let ledData = Data([0, 0b00101])
        _ = PlayerLedsCommand.parse(ledData)

        let allocs = try measureThreadAllocations {
            var idx = 0
            while idx < 1000 {
                let leds = PlayerLedsCommand.parse(ledData)
                precondition(leds != nil)
                idx += 1
            }
        }
        XCTAssertEqual(allocs, 0, "PlayerLedsCommand.parse must perform 0 heap allocations")
    }

    func testFrameStoreSteadyStateShardIngestPerformsZeroHeapAllocations() throws {
        var store = FrameStore(maxFrameBytes: 65536)
        let frameSize = 4000
        let plan = try XCTUnwrap(ShardPlan(frameBytes: frameSize, dataShards: 4))
        let shardPayload = [UInt8](repeating: 0x5A, count: plan.shardSize)

        shardPayload.withUnsafeBytes { raw in
            var frame: UInt32 = 1
            while frame <= 10 {
                let header = Self.makeVideoHeader(frame: frame, shard: 0, frameSize: frameSize)
                store.ingestVideo(header, payload: raw, arrivalUs: UInt64(frame) * 16000) { _ in }
                frame += 1
            }
        }
        store.resetVideoState(maxFrameBytes: 65536)

        let allocs = try measureThreadAllocations {
            shardPayload.withUnsafeBytes { raw in
                var frame: UInt32 = 1
                while frame <= 10 {
                    var shard: UInt16 = 0
                    while shard < 3 {
                        let header = Self.makeVideoHeader(frame: frame, shard: shard, frameSize: frameSize)
                        store.ingestVideo(header, payload: raw, arrivalUs: 1000) { _ in }
                        shard += 1
                    }
                    // On the steady-state no-late-gap path, lateGap returns nil with 0 allocations.
                    _ = store.lateGap(nowUs: 1500)
                    frame += 1
                }
            }
        }
        XCTAssertEqual(allocs, 0, "steady-state FrameStore shard ingest & lateGap must perform 0 heap allocations")
    }

    private static func makeVideoHeader(frame: UInt32, shard: UInt16, frameSize: Int) -> ScreenWire.VideoHeader {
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
