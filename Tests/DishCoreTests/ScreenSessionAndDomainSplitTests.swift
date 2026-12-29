// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

/// Verifies `ScreenSessionReducer` (`MS-IOS-01..08`), `StreamSettingsCascade+DomainSplit`
/// (`D-110`), and `FrameStore` cold-reset slab trimming (`APP-EDGE-24`).
final class ScreenSessionAndDomainSplitTests: XCTestCase {

    func testHttp201OpensMediaLaneAndSurvivesGuestGetScreenSnapshot() {
        let initial = ScreenPcState(speaksProtocol8: true, screenGranted: true)
        let offer = ScreenStreamOfferInfo(
            streamId: "7",
            numericStreamId: 7,
            port: 9880,
            salt: String(repeating: "aa", count: 16),
            viewerTag: "0011223344556677",
            aead: "chacha20poly1305",
            audioChannels: 6,
            capturedChannels: 6
        )
        let created = reduceScreenSession(initial, .http201StreamCreated(offer: offer, displayId: "disp:0", audioRoute: .withStream))
        XCTAssertEqual(created.effects, [.openMediaLane(offer), .openPlaySurface, .autoBindControllers])
        XCTAssertTrue(created.state.isSelfStreaming)
        XCTAssertEqual(created.state.playCta, .returnToStream)

        // Guest-scoped GET /api/screen reports videoPlacement == .none & empty roster; v8 lane MUST survive!
        let guestSnap = ScreenPcSnapshot(
            videoPlacement: .none,
            activeViewerCount: 2,
            activeVideoStreams: 2,
            otherActiveVideoStreams: 1,
            displays: [ScreenDisplayInfo(id: "disp:0", attachCount: 2)]
        )
        let refreshed = reduceScreenSession(created.state, .serverStateRefreshed(guestSnap))
        XCTAssertEqual(refreshed.effects, [], "Guest GET /api/screen must NEVER tear down an active v8 stream")
        XCTAssertTrue(refreshed.state.isSelfStreaming)
        XCTAssertEqual(refreshed.state.activeViewerCount, 2)
    }

    func testPolicy403DoesNotRevokeGrantOnlyScreenNotGrantedDoes() {
        let state = ScreenPcState(speaksProtocol8: true, screenGranted: true)
        let policyErr = ScreenHttpErrorPayload(operation: .createStream, status: 403, code: "FORBIDDEN", error: "admin required")
        let kept = reduceScreenSession(state, .httpError(policyErr))
        XCTAssertTrue(kept.state.screenGranted)
        XCTAssertFalse(kept.effects.contains(.revokeScreenGrant))

        let revokedErr = ScreenHttpErrorPayload(
            operation: .fetchState,
            status: 403,
            code: ProtocolConstants.authCodeScreenNotGranted,
            error: "not granted"
        )
        let revoked = reduceScreenSession(state, .httpError(revokedErr))
        XCTAssertFalse(revoked.state.screenGranted)
        XCTAssertTrue(revoked.effects.contains(.revokeScreenGrant))
    }

    func testBackgroundAndAdminStoppedEmitExactV8Effects() {
        let active = ScreenPcState(
            speaksProtocol8: true,
            screenGranted: true,
            ownership: .v8(streamId: "42", numericStreamId: 42, displayId: "disp:0", audioRoute: .withStream)
        )
        let bg = reduceScreenSession(active, .backgrounded)
        XCTAssertEqual(bg.effects, [.deleteV8Stream(streamId: "42", stopApp: false), .teardownMediaLane, .closePlaySurface])
        XCTAssertEqual(bg.state.ownership, .none)

        let adminEnded = reduceScreenSession(active, .mediaStreamEnded(numericStreamId: 42, reason: .adminStopped))
        XCTAssertEqual(adminEnded.effects, [.teardownMediaLane, .closePlaySurface, .surfaceAdminStopped])
        XCTAssertEqual(adminEnded.state.ownership, .none)
    }

    func testDomainSplitIsolatesVideoAndAudioOverridesAndMoonlightFastPath() {
        let mixed = SparseStreamSettings(
            resolution: .p4k,
            frameRate: .fps120,
            hdr: .on,
            audio: .surround71,
            soundStrategy: .virtualSink
        )
        XCTAssertTrue(mixed.hasVideoOverrides)
        XCTAssertTrue(mixed.hasAudioOverrides)

        let videoOnly = mixed.videoOnly()
        XCTAssertTrue(videoOnly.hasVideoOverrides)
        XCTAssertFalse(videoOnly.hasAudioOverrides)
        XCTAssertEqual(videoOnly.resolution, .p4k)
        XCTAssertNil(videoOnly.audio)
        XCTAssertNil(videoOnly.soundStrategy)

        let audioOnly = mixed.audioOnly()
        XCTAssertFalse(audioOnly.hasVideoOverrides)
        XCTAssertTrue(audioOnly.hasAudioOverrides)
        XCTAssertEqual(audioOnly.audio, .surround71)
        XCTAssertEqual(audioOnly.soundStrategy, .virtualSink)

        let clearedVideo = mixed.clearingVideo()
        XCTAssertFalse(clearedVideo.hasVideoOverrides)
        XCTAssertEqual(clearedVideo.audio, .surround71)
        XCTAssertEqual(clearedVideo.soundStrategy, .virtualSink)

        let clearedAudio = mixed.clearingAudio()
        XCTAssertTrue(clearedAudio.hasVideoOverrides)
        XCTAssertFalse(clearedAudio.hasAudioOverrides)

        // D-110: Moonlight pacing, sessionMode, and soundStrategy require no server reconfigure.
        var from = StreamQuickSettings.defaults
        var to = StreamQuickSettings.defaults
        to.pacingMode = .lowestLatency
        to.sessionMode = .desktop
        to.soundStrategy = .virtualSink
        XCTAssertEqual(StreamReconfigureFastPath.classify(from: from, to: to, isSatellite: false), .none)
        from.hdr = .off
        to.hdr = .on
        XCTAssertEqual(StreamReconfigureFastPath.classify(from: from, to: to, isSatellite: false), .fastPath3)
    }

    func testVirtualDisplayDriverVersionStateAndAudioSourceWireDecoders() {
        XCTAssertEqual(VirtualDisplayDriverVersionState(wireName: "current"), .current)
        XCTAssertEqual(VirtualDisplayDriverVersionState(wireName: "outdated"), .outdated)
        XCTAssertEqual(VirtualDisplayDriverVersionState(wireName: "newer"), .newer)
        XCTAssertEqual(VirtualDisplayDriverVersionState(wireName: "not_installed"), .notInstalled)
        XCTAssertEqual(VirtualDisplayDriverVersionState(wireName: "unhealthy"), .unhealthy)
        XCTAssertEqual(VirtualDisplayDriverVersionState(wireName: "unexpected"), .unknown)
        XCTAssertEqual(ScreenAudioSourceV8(wireName: "system_default"), .systemDefault)
        XCTAssertEqual(ScreenAudioSourceV8(wireName: "app_process"), .appProcess)
        XCTAssertEqual(ScreenAudioSourceV8(wireName: "exclude_voice"), .excludeVoice)
    }

    func testFrameStoreTrimsOversizedSlabOnColdReset() {
        var store = FrameStore(maxFrameBytes: 4_194_304)
        let shard = [UInt8](repeating: 0xAA, count: 1000)
        var completedBig = 0
        shard.withUnsafeBytes { raw in
            for idx in 0 ..< 600 {
                let hdr = makeVideoHeader(frame: 1, bytes: 600_000, shards: 600, shard: UInt16(idx), sendUs: 1000)
                store.ingestVideo(hdr, payload: raw, arrivalUs: 2000) { _, bytes in
                    completedBig = bytes.count
                }
            }
        }
        XCTAssertEqual(completedBig, 600_000)
        store.resetVideoState(maxFrameBytes: 65_536)
        var completed = 0
        let small = [UInt8](repeating: 0x55, count: 1024)
        small.withUnsafeBytes { raw in
            let hdr = makeVideoHeader(frame: 2, bytes: 1024, shards: 1, shard: 0, sendUs: 2000)
            store.ingestVideo(hdr, payload: raw, arrivalUs: 3000) { _, bytes in
                completed = bytes.count
            }
        }
        XCTAssertEqual(completed, 1024)
    }

    private func makeVideoHeader(
        frame: UInt32,
        bytes: UInt32,
        shards: UInt16,
        shard: UInt16,
        sendUs: UInt32
    ) -> ScreenWire.VideoHeader {
        ScreenWire.VideoHeader(
            flags: MediaFlags.videoKeyframe,
            capture10us: 10,
            frame: frame,
            refFrame: 0,
            frameBytes: bytes,
            dataShards: shards,
            parityShards: 0,
            shard: shard,
            encode10us: 10,
            sendTimeUs: sendUs,
            captureAgeUs: 100
        )
    }
}
