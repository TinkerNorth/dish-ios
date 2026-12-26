// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

/// Unit tests for `ReplayWindow`, `FrameStore`, `DecoderLoad`,
/// `WindowedMinimum`, `StreamClock`, `ScreenDecisions` and protocol 6 wire helpers.
final class ScreenCoreUnitTests: XCTestCase {

    // MARK: - ReplayWindow

    func testReplayWindowCoversExact16384DistanceAndRejectsDuplicatesAndStale() {
        var window = ReplayWindow()
        XCTAssertTrue(window.fresh(0))
        window.accept(0)
        XCTAssertFalse(window.fresh(0))
        XCTAssertTrue(window.fresh(16384))
        window.accept(16384)
        XCTAssertFalse(window.fresh(0), "packet 0 already accepted")
        XCTAssertTrue(window.fresh(1), "distance 16383 is inside window")
        window.accept(1)
        XCTAssertFalse(window.fresh(1))
        window.accept(16385)
        XCTAssertFalse(window.fresh(0), "distance 16385 is outside window")
        XCTAssertTrue(window.fresh(2), "distance 16383 is inside window")
        window.accept(50000)
        XCTAssertFalse(window.fresh(33615), "distance 16385 is outside after large jump")
        XCTAssertTrue(window.fresh(33616), "distance 16384 is exact lower boundary")
    }

    // MARK: - FrameStore

    func testFrameStoreReportsLateGapAfterOneMillisecondAndIdleTail() {
        var store = FrameStore()
        // Frame 1 needs 2 data shards; deliver only shard 0.
        let shard0 = MediaVideoPacket(
            flags: MediaFlags.videoKeyframe,
            frame: 1,
            refFrame: 0,
            frameBytes: 1200,
            dataShards: 2,
            parityShards: 1,
            shard: 0,
            sendTimeUs: 1000,
            captureAgeUs: 500,
            payload: Data(repeating: 0xAA, count: 600)
        )
        XCTAssertEqual(store.ingestVideo(shard0, arrivalUs: 10000), [])
        XCTAssertNil(store.lateGap(nowUs: 20000), "no newer frame or IDLE yet")

        // IDLE naming frame 1 marks frame 1 tail late after 1000 us.
        store.ingestIdle(MediaIdlePacket(state: 0, newestFrame: 1, sendTimeUs: 2000), arrivalUs: 15000)
        XCTAssertNil(store.lateGap(nowUs: 15999))
        XCTAssertEqual(store.lateGap(nowUs: 16000), FrameGap(frame: 1, needed: [1]))
    }

    func testFrameStoreReportsUnseenFrameGapAndDropsOlderFramesOnKeyframe() {
        var store = FrameStore()
        let frame2 = MediaVideoPacket(
            flags: 0,
            frame: 2,
            refFrame: 1,
            frameBytes: 500,
            dataShards: 1,
            parityShards: 0,
            shard: 0,
            sendTimeUs: 2000,
            captureAgeUs: 100,
            payload: Data(repeating: 0x22, count: 500)
        )
        XCTAssertEqual(store.ingestVideo(frame2, arrivalUs: 20000), [])
        XCTAssertEqual(store.lateGap(nowUs: 21000), FrameGap(frame: 1, needed: []), "unseen frame reports empty needed")

        // Keyframe 3 arrives: drops older frames 1 and 2 and emits frame 3 immediately.
        let frame3 = MediaVideoPacket(
            flags: MediaFlags.videoKeyframe,
            frame: 3,
            refFrame: 0,
            frameBytes: 300,
            dataShards: 1,
            parityShards: 0,
            shard: 0,
            sendTimeUs: 3000,
            captureAgeUs: 100,
            payload: Data(repeating: 0x33, count: 300)
        )
        let ready = store.ingestVideo(frame3, arrivalUs: 22000)
        XCTAssertEqual(ready.map(\.frame), [3])
        XCTAssertNil(store.lateGap(nowUs: 30000), "dropped older frames no longer report GAP")
        XCTAssertTrue(store.needKeyframe, "needKeyframe stays true until keyframe picture leaves decoder")
        store.markPictureDecoded(frame: 3, isKeyframe: true)
        XCTAssertFalse(store.needKeyframe)
        XCTAssertEqual(store.ackFrame, 3)
        XCTAssertEqual(store.ackMask, 0)
    }

    func testFrameStoreAckMaskTracksOutOfOrderAndSequentialDecodedFrames() {
        var store = FrameStore()
        store.markPictureDecoded(frame: 10, isKeyframe: true)
        store.markPictureDecoded(frame: 12, isKeyframe: false)
        XCTAssertEqual(store.ackFrame, 12)
        XCTAssertEqual(store.ackMask, 0b10, "frame 10 is ackFrame - 2 => bit 1")
        store.markPictureDecoded(frame: 11, isKeyframe: false)
        XCTAssertEqual(store.ackMask, 0b11, "frame 11 sets bit 0")
    }

    // MARK: - DecoderLoad

    func testDecoderLoadTurnsBehindOnWaitingThresholdAndMeasuresDecode10us() {
        var load = DecoderLoad()
        // First picture leaves with 0 remaining => baseline = 0.
        XCTAssertFalse(load.frameSubmitted(at: 0))
        XCTAssertFalse(load.pictureLeft(at: 5000))
        XCTAssertEqual(load.baseline, 0)
        XCTAssertFalse(load.isBehind)

        // Submit 4 frames without leave => waiting == 4 => turns behind immediately.
        XCTAssertFalse(load.frameSubmitted(at: 10000))
        XCTAssertFalse(load.frameSubmitted(at: 11000))
        XCTAssertFalse(load.frameSubmitted(at: 12000))
        XCTAssertTrue(load.frameSubmitted(at: 13000))
        XCTAssertTrue(load.isBehind)

        // Picture leaves with 3 still waiting => stays behind; next leave measures decode time!
        XCTAssertFalse(load.pictureLeft(at: 30000))
        XCTAssertTrue(load.isBehind)
        XCTAssertEqual(load.decode10us(nowUs: 30000), 0, "first leave after idle had no prior waiting")
        XCTAssertFalse(load.pictureLeft(at: 50000))
        XCTAssertEqual(load.decode10us(nowUs: 50000), 2000, "20_000 us / 10 == 2000")
        // Picture leaves with 1 waiting => clears BEHIND.
        XCTAssertTrue(load.pictureLeft(at: 70000))
        XCTAssertFalse(load.isBehind)
        XCTAssertEqual(load.decode10us(nowUs: 70000), 2000)
        // Samples expire after 2 s.
        XCTAssertEqual(load.decode10us(nowUs: 2_100_000), 0)
    }

    func testDecoderLoadCapsBehindAt100MsGuessAndDetectsTwoSecondStall() {
        var load = DecoderLoad()
        load.frameSubmitted(at: 0)
        load.pictureLeft(at: 1000)
        for index in 0 ..< 4 {
            load.frameSubmitted(at: UInt64(10000 + index * 1000))
        }
        XCTAssertTrue(load.isBehind)
        XCTAssertFalse(load.tick(nowUs: 112_999))
        XCTAssertTrue(load.tick(nowUs: 113_000), "100 ms after behindSinceUs (13_000)")
        XCTAssertFalse(load.isBehind)
        XCTAssertEqual(load.baseline, 4)
        XCTAssertTrue(load.baselineIsGuess)

        // Picture leaves with nothing new submitted => guess is withdrawn,
        // restoring the true minimum baseline (0) and immediately re-entering BEHIND!
        XCTAssertTrue(load.pictureLeft(at: 150_000), "withdrawing guess with 3 waiting re-enters BEHIND")
        XCTAssertFalse(load.baselineIsGuess)
        XCTAssertEqual(load.baseline, 0)
        XCTAssertTrue(load.isBehind)
        XCTAssertEqual(load.waitingFrames, 3)

        // Two-second stall detection from last leave while frames remain in flight.
        XCTAssertFalse(load.isStalled(nowUs: 2_149_999))
        XCTAssertTrue(load.isStalled(nowUs: 2_150_000))
    }

    // MARK: - WindowedMinimum

    func testWindowedMinimumDetectsLatePathAcrossTenSecondsAndTriggersReport() {
        var detector = WindowedMinimum()
        let frameInterval: UInt64 = 16667
        // Baseline delta = 1000 us.
        let obs1 = detector.observe(arrivalUs: 1_001_000, sendTimeUs: 1_000_000, frameIntervalUs: frameInterval)
        XCTAssertEqual(obs1.lateUs, 0)
        XCTAssertFalse(obs1.isLate)
        XCTAssertFalse(obs1.shouldReportNow)

        // Datagram delayed by 20 ms (> 16.667 ms and > 10 ms) => immediate report!
        let obs2 = detector.observe(arrivalUs: 1_041_000, sendTimeUs: 1_020_000, frameIntervalUs: frameInterval)
        XCTAssertEqual(obs2.lateUs, 20000)
        XCTAssertTrue(obs2.isLate)
        XCTAssertTrue(obs2.shouldReportNow)
        detector.noteReportSent(at: 1_041_000)

        // Another late datagram 5 ms later => throttled until frameInterval passes.
        let obs3 = detector.observe(arrivalUs: 1_046_000, sendTimeUs: 1_025_000, frameIntervalUs: frameInterval)
        XCTAssertTrue(obs3.isLate)
        XCTAssertFalse(obs3.shouldReportNow)

        // Datagram no longer late => immediate report on recovery.
        let obs4 = detector.observe(arrivalUs: 1_051_000, sendTimeUs: 1_050_000, frameIntervalUs: frameInterval)
        XCTAssertFalse(obs4.isLate)
        XCTAssertTrue(obs4.shouldReportNow)
        XCTAssertFalse(detector.pathBehind)
    }

    // MARK: - StreamClock

    func testStreamClockKeepsShortestRttAndComputesCaptureToDisplayLatency() {
        var clock = StreamClock()
        // Slow RTT = 20_000 us, offset ≈ +1_000_000 us
        let rtt1 = clock.recordPong(
            MediaPongPacket(seq: 1, clientTimeUs: 2_000_000, hostReceiveUs: 1_010_000, hostSendUs: 1_010_000),
            clientReceiveUs: 2_020_000
        )
        XCTAssertEqual(rtt1, 20000)
        XCTAssertEqual(clock.bestRttUs, 20000)
        XCTAssertEqual(clock.hostToClientOffsetUs, 1_000_000)

        // Faster RTT = 2_000 us, host held 500 us, offset = +999_000 us
        let rtt2 = clock.recordPong(
            MediaPongPacket(seq: 2, clientTimeUs: 3_000_000, hostReceiveUs: 2_002_000, hostSendUs: 2_002_500),
            clientReceiveUs: 3_002_500
        )
        XCTAssertEqual(rtt2, 2000)
        XCTAssertEqual(clock.bestRttUs, 2000)
        XCTAssertEqual(clock.hostToClientOffsetUs, 999_000)

        // Frame captured 4_000 us before sendTime=2_100_000, displayed at client=3_110_000:
        // captureHost = 2_096_000 -> captureClient = 3_095_000 -> latency = 15_000 us.
        let latency = clock.captureToDisplayUs(sendTimeUs: 2_100_000, captureAgeUs: 4000, displayClientUs: 3_110_000)
        XCTAssertEqual(latency, 15000)
    }

    // MARK: - ScreenDecisions (play-states.md)

    func testScreenAccessAndEndingsMatchPlayStatesContractTable() {
        XCTAssertEqual(
            ScreenAccessDecision.resolve(screenCapabilityPresent: false, screenSupported: false, granted: false, denyReason: nil),
            .olderSatellite
        )
        XCTAssertEqual(
            ScreenAccessDecision.resolve(screenCapabilityPresent: true, screenSupported: false, granted: false, denyReason: nil),
            .notSupported
        )
        XCTAssertEqual(
            ScreenAccessDecision.resolve(
                screenCapabilityPresent: true,
                screenSupported: true,
                granted: false,
                denyReason: ProtocolConstants.hostDenyDisabledByHost
            ),
            .disabledByHost
        )
        XCTAssertEqual(
            ScreenAccessDecision.resolve(
                screenCapabilityPresent: true,
                screenSupported: true,
                granted: false,
                denyReason: "futureUnknownReason"
            ),
            .notAvailable
        )
        XCTAssertEqual(ScreenEndReason(wireName: "futureReason"), .stopped)
        XCTAssertEqual(ScreenDecisions.pictureEnding(for: .appExited), .appClosed)
        XCTAssertEqual(ScreenDecisions.pictureEnding(for: .closed), .appClosed)
        XCTAssertEqual(ScreenDecisions.pictureEnding(for: .launchFailed), .couldntStart)
        XCTAssertEqual(ScreenDecisions.pictureEnding(for: .captureFailed), .couldntShowScreen)
        XCTAssertEqual(ScreenDecisions.pictureEnding(for: .viewerLost), .connectionLost)
        XCTAssertEqual(ScreenDecisions.pictureEnding(for: .disabledByHost), .stopped)
        XCTAssertNil(ScreenDecisions.pictureEnding(for: .takenOver))
        XCTAssertNil(ScreenDecisions.pictureEnding(for: .restarted))
        XCTAssertEqual(ScreenDecisions.soundEnding(for: .takenOver), .anotherDeviceTookSound)
        XCTAssertEqual(ScreenDecisions.soundEnding(for: .encoderFailed), .couldntPlaySound)
        XCTAssertEqual(ScreenDecisions.soundEnding(for: .sessionClosed), .soundConnectionLost)
        XCTAssertEqual(ScreenDecisions.soundEnding(for: .stopped), .soundStopped)
    }

    func testActToWireSparseDeltaWritesMatchPlayStatesTable() {
        // Tile while picture is nowhere & sound muted => brings picture here & unmutes to picture.
        XCTAssertEqual(
            ScreenDecisions.writeIntent(for: .playTile(appId: "playnite"), video: .none, audioRoute: .off, hasCurrentApp: false),
            ScreenWriteIntent(app: "playnite", video: "self", audio: "picture")
        )
        // Tile while picture is on TV & sound muted => changes app ONLY, leaves TV & mute intact.
        XCTAssertEqual(
            ScreenDecisions.writeIntent(
                for: .playTile(appId: "playnite"),
                video: .cast(target: "cast:1", name: "Living room TV", sentBySelf: true),
                audioRoute: .off,
                hasCurrentApp: true
            ),
            ScreenWriteIntent(app: "playnite", video: nil, audio: nil)
        )
        // Show here with no current app & sound muted => desktop + self + picture.
        XCTAssertEqual(
            ScreenDecisions.writeIntent(for: .showHere, video: .none, audioRoute: .off, hasCurrentApp: false),
            ScreenWriteIntent(app: "desktop", video: "self", audio: "picture")
        )
        // System stopped sound => audio:"none" ONLY, never "picture".
        XCTAssertEqual(
            ScreenDecisions.writeIntent(for: .systemStoppedSound, video: .otherDevice, audioRoute: .device, hasCurrentApp: true),
            ScreenWriteIntent(app: nil, video: nil, audio: "none")
        )
        // Clean stale viewer when route is picture => video:"none" only.
        XCTAssertEqual(
            ScreenDecisions.writeIntent(
                for: .cleanStaleViewer(videoSelf: true, soundAloneSelf: false),
                video: .selfDevice,
                audioRoute: .picture,
                hasCurrentApp: true
            ),
            ScreenWriteIntent(app: nil, video: "none", audio: nil)
        )
    }

    func testProtocolSixHeartbeatAndScreenStateWireCommands() {
        XCTAssertEqual(ProtocolConstants.protocolVersion, 6)
        XCTAssertTrue(ProtocolConstants.settledSpeaksV6(6))
        XCTAssertFalse(ProtocolConstants.settledSpeaksV6(5))
        XCTAssertEqual(ProtocolConstants.msgScreenState, 0x0018)
        let hb = Encoders.heartbeatScreenPayload(screenEpoch: 0x0102_0304)
        XCTAssertEqual(hb, Data([0x01, 0x02, 0x03, 0x04]))
        XCTAssertEqual(ScreenStateCommand.parse(hb), ScreenStateCommand(screenEpoch: 0x0102_0304))
        XCTAssertNil(ScreenStateCommand.parse(Data([0x01, 0x02, 0x03])))
    }
}
