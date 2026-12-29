// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import Foundation
import XCTest

final class TVParityTests: XCTestCase {

    func testCompanionPairingQrPayloadEmitsVersionOneAndPin() {
        let uri = TVQRCodeGenerator.companionPairingPayload(
            hostName: "Den PC",
            address: "192.168.1.40",
            code: "4821"
        )
        XCTAssertTrue(uri.hasPrefix("dish://pair-relay?"))
        XCTAssertTrue(uri.contains("v=1"))
        XCTAssertTrue(uri.contains("pin=4821"))
        XCTAssertTrue(uri.contains("protocol=satellite"))
    }

    private func makeTvSnapshot() -> ScreenTelemetrySnapshot {
        ScreenTelemetrySnapshot(
            hot: ScreenTelemetryHotValues(
                captureUs: 1500,
                encodeUs: 2100,
                hostQueueUs: 300,
                jitterUs: 200,
                clientDecodeUs: 3000,
                clientPipelineUs: 4200,
                framesDropped: 0,
                hdr10Active: true
            ),
            metadata: ScreenTelemetryMetadata(
                codec: "hevc",
                strategyActive: "virtual_driver_encode",
                soundStrategyActive: "virtual_sink",
                virtualRefreshHz: 60,
                encoderName: "NVENC",
                streamHdr10: true
            )
        )
    }

    private func makeTvStats() -> ScreenStreamStats {
        ScreenStreamStats(
            width: 3840,
            height: 2160,
            fps: 60,
            latencyMs: 10,
            rttMs: 2,
            decodeMs: 3,
            bitsPerSecond: 60_000_000,
            lossPercent: 0.0,
            codec: "hevc",
            hasPicture: true,
            hdr10: true
        )
    }

    private func makeTvAudioHealth() -> AudioHealthMetrics {
        AudioHealthMetrics(
            isRunning: true,
            isPlaying: true,
            locallyMuted: false,
            channels: 6,
            hardwareOutputChannels: 6,
            bufferedFrames: 432,
            targetDepthFrames: 432,
            underrunFrames: 0,
            overrunFrames: 0,
            hardwareBurstFrames: 240,
            driftRate: 1.0
        )
    }

    func testTvFullTelemetryHudFormatsFourteenFieldSnapshotLines() {
        let lines = tvTelemetryLines(
            mode: .full,
            stats: makeTvStats(),
            snapshot: makeTvSnapshot(),
            audioHealth: makeTvAudioHealth(),
            audioState: .soundOn,
            locale: Locale(identifier: "en_US_POSIX")
        )
        let joined = lines.joined(separator: "\n")
        XCTAssertTrue(joined.contains("Cap 1.5 ms"))
        XCTAssertTrue(joined.contains("Enc 2.1 ms (NVENC)"))
        XCTAssertTrue(joined.contains("Pres 1.2 ms"))
        XCTAssertTrue(joined.contains("5.1"))
    }

    func testTvPinBurnedRejectionFormatsRetryCountdown() {
        let server = DiscoveredServer(name: "Den PC", ip: "192.168.1.40", machineId: "den")
        let attempt = PairingAttempt(
            clientPin: "4821",
            phase: .awaiting,
            submittingPin: false,
            rejection: .pinBurned(retryAfterSec: 15),
            rejections: 1,
            elapsedMs: 1000
        )
        let pairing = OpenPairing(server: server, attempt: attempt, requestTimeoutMs: 120_000)
        let state = tvPairSheetViewState(pairing: pairing, moonlight: nil, serverId: server.id, deviceName: "Living Room TV")
        guard case let .satellite(sat) = state.kind else {
            return XCTFail("Expected satellite pair state")
        }
        XCTAssertEqual(sat.pathAError, "Too many PIN attempts. Try again in 15 seconds.")
    }

    func testTvMultiStreamJoinSurfacesConflictFallbackAndCanonicalReasonCopy() {
        let conflict = MultiStreamConflictNotice(
            code: ProtocolConstants.v8ErrorVirtualDisplayDriverOutdated,
            message: "outdated",
            fallbackAttachDisplayId: "disp-0"
        )
        let facts = MultiStreamFacts(
            enabled: true,
            canCreateVirtualDisplayFlag: false,
            separateScreenReason: "single_display_only",
            joinConflict: conflict
        )
        let state = tvMultiStreamJoinState(pcName: "Living Room PC", facts: facts)
        XCTAssertEqual(state.conflictFallbackDisplayId, "disp-0")
        XCTAssertEqual(state.conflictMessage, "Update the virtual display driver on this PC to start a separate screen.")
        XCTAssertEqual(
            state.startNewDisabledNote,
            "This PC has one monitor and no virtual display driver installed."
        )
    }
}
