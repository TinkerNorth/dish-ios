// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation
import Synchronization
import XCTest
@testable import DishEngine

/// Round-3 Darwin `malloc_logger` 0-allocation proofs for surround remap / BS.775
/// fold-down (`APP-EDGE-08/12`) and `PadFeed` Play chord + UI suppression hot paths (`LH-XPLAT-10`).
final class Round3HotPathAllocationTests: XCTestCase {

    private typealias MallocLoggerFn = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    private static let mallocLogTypeAllocate: UInt32 = 2
    private static let targetThread = Atomic<UInt>(0)
    private static let allocCount = Atomic<Int>(0)

    private static let loggerCallback: MallocLoggerFn = { type, _, _, _, _, _ in
        guard (type & Round3HotPathAllocationTests.mallocLogTypeAllocate) != 0 else { return }
        let target = Round3HotPathAllocationTests.targetThread.load(ordering: .relaxed)
        guard target != 0 else { return }
        if UInt(bitPattern: pthread_self()) == target {
            Round3HotPathAllocationTests.allocCount.wrappingAdd(1, ordering: .relaxed)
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

    func testMpeg71CRemapAndFold8To6PerformZeroHeapAllocations() throws {
        var vorbis71 = [Float](repeating: 0.25, count: 240 * 8)
        var dst51 = [Float](repeating: 0, count: 240 * 6)
        let allocs = try vorbis71.withUnsafeMutableBufferPointer { srcBuf in
            try dst51.withUnsafeMutableBufferPointer { dstBuf in
                let srcPtr = try XCTUnwrap(srcBuf.baseAddress)
                let dstPtr = try XCTUnwrap(dstBuf.baseAddress)
                AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(srcPtr, frameCount: 240, channels: 8)
                AudioChannelLayoutMath.fold8To6(src: srcPtr, dst: dstPtr, frameCount: 240)
                return try measureThreadAllocations {
                    var iter = 0
                    while iter < 500 {
                        AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(srcPtr, frameCount: 240, channels: 8)
                        AudioChannelLayoutMath.fold8To6(src: srcPtr, dst: dstPtr, frameCount: 240)
                        iter += 1
                    }
                }
            }
        }
        XCTAssertEqual(allocs, 0, "MPEG_7_1_C Vorbis remap + BS.775 8->6 fold-down must perform 0 heap allocations")
    }

    @MainActor
    func testPadFeedChordAndSuppressionPerformZeroHeapAllocations() throws {
        let processor = GamepadInputProcessor(untunedZones: GamepadInputProcessor.Deadzones())
        let feed = processor.feed(for: "pad-rt")
        let noopSink = NoopPadSink()
        let route = Route(sink: noopSink, slot: 0, flags: ForwardingFlags(motion: true, touchpad: true))
        feed.post(route: route)
        feed.setPlayChordCallbacks(PlayChordCallbacks(onOverlayChord: {}, onModeToggleChord: {}))
        feed.setOwnershipMode(.playGameWithChords)

        let normal = GamepadReport(buttons: WireButton.faceA.bit, lx: 12000, ry: -8000)
        let startDown = GamepadReport(buttons: WireButton.start.bit)
        feed.publish(normal, nowNs: 1_000_000)
        feed.publish(.released, nowNs: 2_000_000)

        let allocs = try measureThreadAllocations {
            var idx: UInt64 = 1
            while idx <= 500 {
                feed.publish(normal, nowNs: idx * 4_000_000)
                feed.publish(startDown, nowNs: idx * 4_000_000 + 1_000_000)
                feed.publish(.released, nowNs: idx * 4_000_000 + 2_000_000)
                idx += 1
            }
        }
        XCTAssertEqual(allocs, 0, "PadFeed zero-leak Play chord publishing must perform 0 heap allocations")
    }

    func testMediaTelemetryAccumulatorAndWireStatePerformZeroHeapAllocations() throws {
        var acc = MediaTelemetryAccumulator(streamHdr10: false)
        var wire = makeTestWireState()
        acc.seedWindows(nowUs: 1_000_000)
        wire.seedTimers(nowUs: 1_000_000)
        _ = acc.noteReceivedDatagram(bytes: 1200, packetNumber: 1, receivedPackets: 1, nowUs: 1_000_000)
        acc.notePongRtt(4000)
        _ = acc.hotValues(bestRttUs: 4000)

        let allocs = try measureThreadAllocations {
            var idx: UInt64 = 2
            while idx <= 500 {
                let nowUs = 1_000_000 &+ idx &* 4000
                _ = acc.noteReceivedDatagram(bytes: 1200, packetNumber: idx, receivedPackets: idx, nowUs: nowUs)
                acc.notePongRtt(4000 &+ (idx & 0xFF))
                let event = makeTestDecodedEvent(frame: UInt32(idx), arrivalUs: nowUs &- 2500)
                _ = acc.noteDecodedFrame(event, streamHdr10: wire.streamHdr10, captureToDisplayUs: 9000, nowUs: nowUs)
                _ = acc.hotValues(bestRttUs: 4000)
                _ = wire.frameIntervalUs
                idx &+= 1
            }
        }
        XCTAssertEqual(allocs, 0, "MediaTelemetryAccumulator + MediaWireState steady-state updates must perform 0 heap allocations")
    }

    private func makeTestWireState() -> MediaWireState {
        MediaWireState(
            videoEnabled: true,
            audioEnabled: true,
            audioChannels: 6,
            codec: .hevc,
            videoFps: 120,
            streamHdr10: false,
            streamChroma444: false,
            maxFrameBytes: 512_000
        )
    }

    private func makeTestDecodedEvent(frame: UInt32, arrivalUs: UInt64) -> DecodedVideoEvent {
        DecodedVideoEvent(
            frame: frame,
            isKeyframe: false,
            captureUs: 1000,
            encodeUs: 1800,
            captureAgeUs: 3200,
            arrivalUs: arrivalUs,
            decodeUs: 2100,
            width: 1920,
            height: 1080,
            failed: false
        )
    }
}

private final class NoopPadSink: PadSink, Sendable {
    func send(_: GamepadReport, slot _: SlotIndex) {}
    func send(_: MotionSample, timestampDeltaUs _: UInt32, slot _: SlotIndex) {}
    func send(_: TouchpadSample, eventTimeMs _: UInt32, slot _: SlotIndex) {}
    func send(battery _: BatteryReading, slot _: SlotIndex) {}
}
